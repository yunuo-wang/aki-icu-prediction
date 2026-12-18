"""AKI prediction: modeling and evaluation (Luojia Xia's part).

Feature sets (defined by feature_dictionary.csv when available, otherwise by column-name rules):
  snapshot        in_snapshot = 1                               (98 features)
  trajectory      in_trajectory = 1                             (241 features)
  trajectory_noCr trajectory minus creatinine_trajectory = 1    (236 features; first_creatinine kept)

Models: L2 logistic regression and LightGBM, evaluated with the same stratified 5-fold split.
All preprocessing (imputation, clipping, scaling, one-hot encoding) is fit inside each training fold.

Run:  python aki_modeling.py   (full run, writes results/ and figures/)
"""
from __future__ import annotations

import argparse
import json
import time
import warnings
from pathlib import Path

import lightgbm as lgb
import matplotlib

matplotlib.use("Agg")
import matplotlib.pyplot as plt
import numpy as np
import pandas as pd
from sklearn.base import BaseEstimator, TransformerMixin
from sklearn.compose import ColumnTransformer
from sklearn.impute import SimpleImputer
from sklearn.linear_model import LogisticRegression, LogisticRegressionCV
from sklearn.metrics import average_precision_score, brier_score_loss, roc_auc_score
from sklearn.model_selection import StratifiedKFold, train_test_split
from sklearn.pipeline import Pipeline
from sklearn.preprocessing import OneHotEncoder, SplineTransformer, StandardScaler

warnings.filterwarnings("ignore", category=FutureWarning)
warnings.filterwarnings("ignore", message=".*eval_set.*deprecated.*")

ROOT = Path(__file__).parent
DATA = ROOT / "data" / "analytic_dataset.parquet"
DICT = ROOT / "feature_dictionary.csv"
RES = ROOT / "results"
FIG = ROOT / "figures"

LABEL = "aki_label"
ID_COLS = ["stay_id", "subject_id", LABEL]
CAT_COLS = ["race_group", "admission_group", "careunit_group"]
SEED = 42
N_FOLDS = 5

MODELS = ["lr", "lr_spline", "lgbm"]
MODEL_LABELS = {"lr": "Logistic regression (linear)", "lr_spline": "Logistic regression (splines)",
                "lgbm": "LightGBM (recalibrated)", "lgbm_uncal": "LightGBM (uncalibrated)"}
SET_LABELS = {
    "snapshot": "Snapshot",
    "trajectory": "Trajectory",
    "trajectory_noCr": "Trajectory − Cr trajectory",
}


# ----------------------------------------------------------------------------- data
def load_data(path: Path = DATA) -> pd.DataFrame:
    df = pd.read_parquet(path) if path.suffix == ".parquet" else pd.read_csv(path)
    assert df["stay_id"].is_unique, "expected one row per ICU stay"
    assert df["subject_id"].is_unique, "expected one row per patient"
    df[LABEL] = df[LABEL].astype(int)
    for c in df.columns:
        if c in CAT_COLS:
            df[c] = df[c].astype("string")
        elif c not in ID_COLS and df[c].dtype == "object":
            df[c] = pd.to_numeric(df[c], errors="coerce")
        elif str(df[c].dtype) in ("Int64", "Float64", "boolean", "dbdate"):
            df[c] = df[c].astype("float64")
    return df


def _dict_name_col(d: pd.DataFrame) -> str:
    for c in ["column", "column_name", "feature", "feature_name", "variable", "name", "col"]:
        if c in d.columns:
            return c
    return d.columns[0]


def feature_sets(df: pd.DataFrame, dict_path: Path = DICT) -> dict[str, list[str]]:
    all_feats = [c for c in df.columns if c not in ID_COLS]
    if dict_path.exists():
        d = pd.read_csv(dict_path)
        name = _dict_name_col(d)

        def pick(flag):
            names = set(d.loc[pd.to_numeric(d[flag], errors="coerce") == 1, name].astype(str))
            return [c for c in all_feats if c in names]

        snap, traj, cr = pick("in_snapshot"), pick("in_trajectory"), pick("creatinine_trajectory")
        source = "feature_dictionary.csv"
    else:
        # Fallback rules taken from handoff_to_luojia.md section 3
        traj = all_feats
        cr = [f"{p}_creatinine" for p in ["last", "min", "max", "delta", "n"] if f"{p}_creatinine" in df]
        summary_prefixes = ("last_", "min_", "max_", "delta_", "n_")
        snap = [c for c in all_feats
                if not c.startswith(summary_prefixes) and not c.startswith("uo_")
                and not (c.startswith("miss_") and "uo" in c)]
        source = "column-name rules (feature_dictionary.csv not found)"
    sets = {
        "snapshot": snap,
        "trajectory": traj,
        "trajectory_noCr": [c for c in traj if c not in set(cr)],
    }
    print(f"Feature sets from {source}: " + ", ".join(f"{k}={len(v)}" for k, v in sets.items()))
    print(f"  creatinine trajectory removed in ablation: {cr}")
    return sets


# ----------------------------------------------------------------------------- models
class Winsorizer(BaseEstimator, TransformerMixin):
    """Clip each column to training-fold [q, 1-q] quantiles (limits LR sensitivity to outliers)."""

    def __init__(self, q: float = 0.005):
        self.q = q

    def fit(self, X, y=None):
        X = np.asarray(X, dtype=float)
        self.lo_ = np.nanquantile(X, self.q, axis=0)
        self.hi_ = np.nanquantile(X, 1 - self.q, axis=0)
        return self

    def transform(self, X):
        return np.clip(np.asarray(X, dtype=float), self.lo_, self.hi_)


def continuous_cols(df: pd.DataFrame, feats: list[str], min_unique: int = 10) -> list[str]:
    """Numeric features with more than `min_unique` distinct values (label-free choice)."""
    return [c for c in feats if c not in CAT_COLS and df[c].nunique(dropna=True) > min_unique]


def make_lr(feats: list[str], spline_cols: list[str] | None = None) -> Pipeline:
    """L2 logistic regression. With `spline_cols`, those continuous features get a cubic B-spline
    basis (4 knots at training-fold quantiles -> 6 basis columns each) so the model can fit
    non-linear (e.g. U-shaped) relationships; all other numeric features stay linear."""
    spline_cols = [c for c in (spline_cols or []) if c in feats]
    num = [c for c in feats if c not in CAT_COLS and c not in spline_cols]
    cat = [c for c in feats if c in CAT_COLS]

    def num_steps():
        return [("impute", SimpleImputer(strategy="median", keep_empty_features=True)),
                ("clip", Winsorizer(0.005))]

    blocks = [("num", Pipeline(num_steps() + [("scale", StandardScaler())]), num)]
    if spline_cols:
        blocks.append(("spline", Pipeline(num_steps() + [
            ("spline", SplineTransformer(n_knots=4, degree=3, knots="quantile", extrapolation="constant")),
            ("scale", StandardScaler()),
        ]), spline_cols))
    blocks.append(("cat", Pipeline([
        ("impute", SimpleImputer(strategy="constant", fill_value="Missing")),
        ("ohe", OneHotEncoder(handle_unknown="ignore", drop="first", sparse_output=False)),
    ]), cat))
    clf = LogisticRegressionCV(
        Cs=[0.0003, 0.001, 0.003, 0.01, 0.03, 0.1, 0.3],
        cv=StratifiedKFold(3, shuffle=True, random_state=SEED),
        scoring="neg_log_loss", penalty="l2", solver="lbfgs", max_iter=5000, n_jobs=-1,
    )
    return Pipeline([("pre", ColumnTransformer(blocks)), ("clf", clf)])


LGBM_PARAMS = dict(
    objective="binary", learning_rate=0.03, n_estimators=3000, num_leaves=31,
    min_child_samples=50, colsample_bytree=0.7, subsample=0.8, subsample_freq=1,
    reg_lambda=1.0, random_state=SEED, n_jobs=-1, verbose=-1,
)


def to_lgb_frame(X: pd.DataFrame) -> pd.DataFrame:
    X = X.copy()
    for c in CAT_COLS:
        if c in X:
            X[c] = X[c].astype("category")
    return X


class RecalibratedLGBM:
    """LightGBM + logistic recalibration (intercept and slope on the log-odds), all fit inside
    the outer training fold:
      1. inner stratified 5-fold: each inner model early-stops on a 15% split of its own training
         part and predicts its inner held-out fold -> inner out-of-fold log-odds;
      2. final model on the whole training fold with n_trees = median inner best iteration;
      3. recalibration logit(p) = a + b * raw_logodds, fit on the inner out-of-fold log-odds."""

    def fit(self, X: pd.DataFrame, y: np.ndarray, n_inner: int = 5):
        X = to_lgb_frame(X)
        inner_raw = np.zeros(len(y))
        iters = []
        for itr, ite in StratifiedKFold(n_inner, shuffle=True, random_state=SEED + 1).split(X, y):
            Xa, Xes, ya, yes = train_test_split(X.iloc[itr], y[itr], test_size=0.15,
                                                stratify=y[itr], random_state=SEED)
            m = lgb.LGBMClassifier(**LGBM_PARAMS)
            m.fit(Xa, ya, eval_set=[(Xes, yes)], eval_metric="binary_logloss",
                  callbacks=[lgb.early_stopping(100, verbose=False)])
            iters.append(m.best_iteration_)
            inner_raw[ite] = m.predict(X.iloc[ite], raw_score=True)
        self.n_trees_ = max(int(np.median(iters)), 50)
        self.model_ = lgb.LGBMClassifier(**{**LGBM_PARAMS, "n_estimators": self.n_trees_}).fit(X, y)
        rc = LogisticRegression(C=np.inf, max_iter=1000).fit(inner_raw.reshape(-1, 1), y)
        self.cal_a_, self.cal_b_ = float(rc.intercept_[0]), float(rc.coef_[0, 0])
        return self

    def raw(self, X):
        return self.model_.predict(to_lgb_frame(X), raw_score=True)

    def predict_proba(self, X, calibrated: bool = True):
        r = self.raw(X)
        return 1 / (1 + np.exp(-((self.cal_a_ + self.cal_b_ * r) if calibrated else r)))


# ----------------------------------------------------------------------------- CV
def run_cv(df: pd.DataFrame, sets: dict[str, list[str]], do_shap: bool = True):
    y = df[LABEL].to_numpy()
    folds = np.zeros(len(df), dtype=int)
    for k, (_, te) in enumerate(StratifiedKFold(N_FOLDS, shuffle=True, random_state=SEED).split(df, y)):
        folds[te] = k

    oof = pd.DataFrame({"stay_id": df["stay_id"].to_numpy(), "fold": folds, LABEL: y})
    shap_store, info = {}, []
    for set_name, feats in sets.items():
        shap_vals = np.zeros((len(df), len(feats)))
        spl = continuous_cols(df, feats)
        for model in MODELS:
            col = f"{model}__{set_name}"
            oof[col] = np.nan
            if model == "lgbm":
                oof[f"lgbm_uncal__{set_name}"] = np.nan
            t0 = time.time()
            for k in range(N_FOLDS):
                tr, te = folds != k, folds == k
                Xtr, Xte = df.loc[tr, feats], df.loc[te, feats]
                if model in ("lr", "lr_spline"):
                    m = make_lr(feats, spl if model == "lr_spline" else None).fit(Xtr, y[tr])
                    oof.loc[te, col] = m.predict_proba(Xte)[:, 1]
                    info.append({"model": model, "set": set_name, "fold": k,
                                 "C": float(m.named_steps["clf"].C_[0]),
                                 "n_spline_features": len(spl) if model == "lr_spline" else 0})
                else:
                    m = RecalibratedLGBM().fit(Xtr, y[tr])
                    oof.loc[te, col] = m.predict_proba(Xte)
                    oof.loc[te, f"lgbm_uncal__{set_name}"] = m.predict_proba(Xte, calibrated=False)
                    info.append({"model": model, "set": set_name, "fold": k, "n_trees": m.n_trees_,
                                 "cal_intercept_a": m.cal_a_, "cal_slope_b": m.cal_b_})
                    if do_shap:
                        # TreeSHAP contributions (uncalibrated log-odds scale) on the held-out fold
                        contrib = m.model_.booster_.predict(to_lgb_frame(Xte), pred_contrib=True)
                        shap_vals[te] = contrib[:, :-1]
            auc = roc_auc_score(y, oof[col])
            print(f"  {col:28s} AUROC={auc:.4f} AUPRC={average_precision_score(y, oof[col]):.4f}"
                  f"  ({time.time() - t0:.0f}s)")
        if do_shap:
            shap_store[set_name] = (feats, shap_vals)
    return oof, shap_store, pd.DataFrame(info)


# ----------------------------------------------------------------------------- metrics
def _logit(p):
    p = np.clip(p, 1e-6, 1 - 1e-6)
    return np.log(p / (1 - p))


def calibration_intercept_slope(y, p):
    """Calibration-in-the-large (intercept with logit(p) as offset) and calibration slope."""
    lp = _logit(p)
    slope_m = LogisticRegression(penalty=None, max_iter=1000).fit(lp.reshape(-1, 1), y)
    slope = float(slope_m.coef_[0, 0])
    a = 0.0  # Newton iterations for intercept-only model with offset
    for _ in range(50):
        mu = 1 / (1 + np.exp(-(a + lp)))
        step = np.sum(y - mu) / np.sum(mu * (1 - mu))
        a += step
        if abs(step) < 1e-10:
            break
    return float(a), slope


def point_metrics(y, p) -> dict:
    ci, cs = calibration_intercept_slope(y, p)
    return {"AUROC": roc_auc_score(y, p), "AUPRC": average_precision_score(y, p),
            "Brier": brier_score_loss(y, p), "cal_intercept": ci, "cal_slope": cs,
            "mean_pred": float(np.mean(p)), "obs_rate": float(np.mean(y))}


def bootstrap(oof: pd.DataFrame, cols: list[str], comparisons: list[tuple[str, str]],
              n_boot: int = 2000, seed: int = SEED):
    """Patient-level nonparametric bootstrap (stratified by outcome) of AUROC / AUPRC
    for each model and paired differences (same resample for both models)."""
    rng = np.random.default_rng(seed)
    y = oof[LABEL].to_numpy()
    P = {c: oof[c].to_numpy() for c in cols}
    pos, neg = np.where(y == 1)[0], np.where(y == 0)[0]
    stats = {(c, m): np.empty(n_boot) for c in cols for m in ("AUROC", "AUPRC")}
    for b in range(n_boot):
        idx = np.concatenate([rng.choice(pos, len(pos)), rng.choice(neg, len(neg))])
        yb = y[idx]
        for c in cols:
            stats[(c, "AUROC")][b] = roc_auc_score(yb, P[c][idx])
            stats[(c, "AUPRC")][b] = average_precision_score(yb, P[c][idx])

    rows = []
    for c in cols:
        for m in ("AUROC", "AUPRC"):
            est = roc_auc_score(y, P[c]) if m == "AUROC" else average_precision_score(y, P[c])
            lo, hi = np.percentile(stats[(c, m)], [2.5, 97.5])
            rows.append({"model": c, "metric": m, "estimate": est, "ci_low": lo, "ci_high": hi})
    single = pd.DataFrame(rows)

    rows = []
    for a, b_ in comparisons:
        for m in ("AUROC", "AUPRC"):
            fa = roc_auc_score if m == "AUROC" else average_precision_score
            est = fa(y, P[a]) - fa(y, P[b_])
            d = stats[(a, m)] - stats[(b_, m)]
            lo, hi = np.percentile(d, [2.5, 97.5])
            p_two = min(1.0, 2 * min(np.mean(d <= 0), np.mean(d >= 0)))
            rows.append({"comparison": f"{a}  minus  {b_}", "metric": m, "difference": est,
                         "ci_low": lo, "ci_high": hi, "bootstrap_p": p_two})
    return single, pd.DataFrame(rows)


# ----------------------------------------------------------------------------- figures
COLORS = {"snapshot": "#4C72B0", "trajectory": "#C44E52", "trajectory_noCr": "#DD8452"}
STYLES = {"lr": ":", "lr_spline": "--", "lgbm": "-", "lgbm_uncal": "-."}


def plot_roc_pr(oof, cols, path, models=("lr_spline", "lgbm")):
    from sklearn.metrics import precision_recall_curve, roc_curve
    y = oof[LABEL].to_numpy()
    cols = [c for c in cols if c.split("__")[0] in models]
    fig, ax = plt.subplots(1, 2, figsize=(12, 5.2))
    for c in cols:
        model, s = c.split("__")
        lab = f"{MODEL_LABELS[model]} · {SET_LABELS[s]}"
        fpr, tpr, _ = roc_curve(y, oof[c])
        ax[0].plot(fpr, tpr, STYLES[model], color=COLORS[s], lw=1.6,
                   label=f"{lab} ({roc_auc_score(y, oof[c]):.3f})")
        pr, rc, _ = precision_recall_curve(y, oof[c])
        ax[1].plot(rc, pr, STYLES[model], color=COLORS[s], lw=1.6,
                   label=f"{lab} ({average_precision_score(y, oof[c]):.3f})")
    ax[0].plot([0, 1], [0, 1], ":", color="grey", lw=1)
    ax[1].axhline(y.mean(), ls=":", color="grey", lw=1, label=f"Prevalence ({y.mean():.3f})")
    ax[0].set(xlabel="1 − Specificity", ylabel="Sensitivity", title="ROC (out-of-fold, 5-fold CV)")
    ax[1].set(xlabel="Recall", ylabel="Precision", title="Precision–recall (out-of-fold)")
    for a in ax:
        a.legend(fontsize=8, loc="lower right" if a is ax[0] else "upper right", frameon=False)
        a.grid(alpha=0.3)
    fig.tight_layout()
    fig.savefig(path, dpi=200)
    plt.close(fig)


def plot_calibration(oof, cols, path, n_bins=10):
    y = oof[LABEL].to_numpy()
    panels = ["lr", "lr_spline", "lgbm_uncal", "lgbm"]
    fig, axes = plt.subplots(2, 2, figsize=(12, 10.4))
    for ax, model in zip(axes.ravel(), panels):
        mx = 0
        for c in [c for c in cols if c.startswith(model + "__")]:
            s = c.split("__")[1]
            p = oof[c].to_numpy()
            q = pd.qcut(p, n_bins, labels=False, duplicates="drop")
            g = pd.DataFrame({"p": p, "y": y, "q": q}).groupby("q").agg(p=("p", "mean"), y=("y", "mean"),
                                                                       n=("y", "size"))
            se = np.sqrt(g.y * (1 - g.y) / g.n)
            ax.errorbar(g.p, g.y, yerr=1.96 * se, fmt="o-", ms=4, lw=1.4, capsize=2,
                        color=COLORS[s], label=SET_LABELS[s])
            mx = max(mx, g.p.max(), (g.y + 1.96 * se).max())
        mx = min(1, mx * 1.1)
        ax.plot([0, mx], [0, mx], ":", color="grey")
        ax.set(xlim=(0, mx), ylim=(0, mx), xlabel="Mean predicted risk (decile)",
               ylabel="Observed AKI rate", title=f"Calibration · {MODEL_LABELS[model]}")
        ax.legend(frameon=False, fontsize=9)
        ax.grid(alpha=0.3)
    fig.tight_layout()
    fig.savefig(path, dpi=200)
    plt.close(fig)


def shap_outputs(df, shap_store, top=20):
    import shap
    tables = []
    for set_name, (feats, vals) in shap_store.items():
        imp = pd.DataFrame({"feature": feats, "mean_abs_shap": np.abs(vals).mean(0)})
        imp = imp.sort_values("mean_abs_shap", ascending=False).reset_index(drop=True)
        imp["rank"] = np.arange(1, len(imp) + 1)
        imp["set"] = set_name
        tables.append(imp)

        X = df[feats].copy()
        for c in CAT_COLS:
            if c in X:
                X[c] = X[c].astype("category").cat.codes.replace(-1, np.nan)
        plt.figure()
        shap.summary_plot(vals, X.astype(float), max_display=top, show=False, plot_size=(9, 0.38 * top + 1.5))
        plt.title(f"SHAP · LightGBM · {SET_LABELS[set_name]} (out-of-fold)", fontsize=11)
        plt.tight_layout()
        plt.savefig(FIG / f"shap_beeswarm_{set_name}.png", dpi=200, bbox_inches="tight")
        plt.close("all")
    out = pd.concat(tables)
    out.to_csv(RES / "shap_importance_lgbm.csv", index=False)

    # side-by-side bar of top features
    fig, axes = plt.subplots(1, len(shap_store), figsize=(6 * len(shap_store), 0.32 * top + 1.5))
    for ax, (set_name, _) in zip(np.atleast_1d(axes), shap_store.items()):
        t = out[out.set == set_name].head(top)[::-1]
        ax.barh(t.feature, t.mean_abs_shap, color=COLORS[set_name])
        ax.set(title=SET_LABELS[set_name], xlabel="mean |SHAP| (log-odds)")
        ax.tick_params(axis="y", labelsize=8)
    fig.suptitle("LightGBM feature importance (out-of-fold TreeSHAP)")
    fig.tight_layout()
    fig.savefig(FIG / "shap_bar_top20.png", dpi=200)
    plt.close(fig)
    return out


# ----------------------------------------------------------------------------- main
def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--data", default=str(DATA))
    ap.add_argument("--n-boot", type=int, default=2000)
    ap.add_argument("--no-shap", action="store_true")
    args = ap.parse_args()
    RES.mkdir(exist_ok=True)
    FIG.mkdir(exist_ok=True)

    df = load_data(Path(args.data))
    print(f"Loaded {len(df):,} stays, {df[LABEL].sum():,} AKI ({df[LABEL].mean():.2%})")
    sets = feature_sets(df)
    (RES / "feature_sets.json").write_text(json.dumps(sets, indent=1))

    oof, shap_store, info = run_cv(df, sets, do_shap=not args.no_shap)
    oof.to_csv(RES / "oof_predictions.csv", index=False)
    info.to_csv(RES / "fold_tuning_info.csv", index=False)
    all_cols = [c for c in oof.columns if "__" in c]          # includes lgbm_uncal
    cols = [c for c in all_cols if not c.startswith("lgbm_uncal")]

    # per-fold metrics (mean ± SD across folds)
    rows = []
    for c in all_cols:
        for k in range(N_FOLDS):
            s = oof[oof.fold == k]
            rows.append({"model": c, "fold": k, "AUROC": roc_auc_score(s[LABEL], s[c]),
                         "AUPRC": average_precision_score(s[LABEL], s[c])})
    per_fold = pd.DataFrame(rows)
    per_fold.to_csv(RES / "per_fold_metrics.csv", index=False)

    y = oof[LABEL].to_numpy()
    pooled = pd.DataFrame({c: point_metrics(y, oof[c].to_numpy()) for c in all_cols}).T
    comparisons = []
    for m in MODELS:
        comparisons += [
            (f"{m}__trajectory", f"{m}__snapshot"),           # main question
            (f"{m}__trajectory_noCr", f"{m}__snapshot"),      # ablation: other 24-h signals beyond Cr trajectory
            (f"{m}__trajectory", f"{m}__trajectory_noCr"),    # contribution of the Cr trajectory
        ]
    for s_ in sets:
        comparisons += [(f"lgbm__{s_}", f"lr_spline__{s_}"),  # LightGBM vs (spline) LR
                        (f"lr_spline__{s_}", f"lr__{s_}")]     # gain from non-linear terms in LR
    print(f"Bootstrap ({args.n_boot} resamples)...")
    single, diffs = bootstrap(oof, cols, comparisons, n_boot=args.n_boot)

    summ = single.pivot(index="model", columns="metric", values=["estimate", "ci_low", "ci_high"])
    table = pd.DataFrame(index=cols)
    for m in ("AUROC", "AUPRC"):
        table[f"{m} (95% CI)"] = [f"{summ.loc[c, ('estimate', m)]:.3f} "
                                 f"({summ.loc[c, ('ci_low', m)]:.3f}–{summ.loc[c, ('ci_high', m)]:.3f})"
                                 for c in cols]
        fm = per_fold.groupby("model")[m].agg(["mean", "std"])
        table[f"{m} fold mean ± SD"] = [f"{fm.loc[c, 'mean']:.3f} ± {fm.loc[c, 'std']:.3f}" for c in cols]
    table["Brier"] = pooled.loc[cols, "Brier"].map("{:.4f}".format)
    table["Cal. intercept"] = pooled.loc[cols, "cal_intercept"].map("{:.2f}".format)
    table["Cal. slope"] = pooled.loc[cols, "cal_slope"].map("{:.2f}".format)
    table["Mean predicted"] = pooled.loc[cols, "mean_pred"].map("{:.4f}".format)
    table.insert(0, "Feature set", [SET_LABELS[c.split("__")[1]] for c in cols])
    table.insert(0, "Model", [MODEL_LABELS[c.split("__")[0]] for c in cols])
    table["n features"] = [len(sets[c.split("__")[1]]) for c in cols]

    single.to_csv(RES / "metrics_bootstrap_ci.csv", index=False)
    diffs.to_csv(RES / "model_differences_bootstrap.csv", index=False)
    pooled.to_csv(RES / "metrics_pooled_oof.csv")
    table.to_csv(RES / "table2_model_performance.csv", index=False)

    plot_roc_pr(oof, cols, FIG / "roc_pr_curves.png")
    plot_calibration(oof, all_cols, FIG / "calibration_curves.png")
    if shap_store:
        shap_outputs(df, shap_store)

    pd.set_option("display.width", 250)
    pd.set_option("display.max_columns", 20)
    print("\n=== Model performance (pooled out-of-fold predictions) ===")
    print(table.to_string(index=False))
    print("\n=== Calibration: LightGBM before vs after recalibration ===")
    print(pooled.loc[[c for c in all_cols if c.startswith("lgbm")],
                     ["Brier", "cal_intercept", "cal_slope", "mean_pred", "obs_rate"]].round(4).to_string())
    print("\n=== Paired differences (bootstrap 95% CI) ===")
    print(diffs.round(4).to_string(index=False))


if __name__ == "__main__":
    main()
