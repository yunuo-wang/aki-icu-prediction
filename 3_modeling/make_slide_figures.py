"""Slide-ready figures (white background, large fonts, no titles - titles go on the slide)."""
from pathlib import Path

import matplotlib

matplotlib.use("Agg")
import matplotlib.pyplot as plt
import pandas as pd
from sklearn.metrics import roc_auc_score, roc_curve

ROOT = Path(__file__).parent
RES, OUT = ROOT / "results", ROOT / "figures" / "slides"
OUT.mkdir(parents=True, exist_ok=True)

INK, INK2, GRID = "#1f1f1f", "#5f5f5f", "#e6e6e6"
SET_COLOR = {"snapshot": "#257de0", "trajectory": "#f47230", "trajectory_noCr": "#00b894"}
SET_NAME = {"snapshot": "Snapshot", "trajectory": "Trajectory", "trajectory_noCr": "Trajectory − Cr"}
MODEL_NAME = {"lr_spline": "Spline LR", "lgbm": "LightGBM"}
MODEL_LS = {"lr_spline": (0, (5, 3)), "lgbm": "-"}

plt.rcParams.update({
    "font.family": "DejaVu Sans", "font.size": 15, "axes.edgecolor": INK2, "axes.labelcolor": INK,
    "xtick.color": INK2, "ytick.color": INK2, "axes.spines.top": False, "axes.spines.right": False,
    "figure.facecolor": "white", "axes.facecolor": "white", "savefig.facecolor": "white",
})

oof = pd.read_csv(RES / "oof_predictions.csv")
y = oof["aki_label"].to_numpy()

# 1. ROC: 2 models x (snapshot, trajectory)
fig, ax = plt.subplots(figsize=(6, 5.4))
for s in ["trajectory", "snapshot"]:
    for m in ["lgbm", "lr_spline"]:
        p = oof[f"{m}__{s}"]
        fpr, tpr, _ = roc_curve(y, p)
        ax.plot(fpr, tpr, ls=MODEL_LS[m], color=SET_COLOR[s], lw=2.2,
                label=f"{SET_NAME[s]} · {MODEL_NAME[m]}  {roc_auc_score(y, p):.3f}")
ax.plot([0, 1], [0, 1], ":", color="#9a9a9a", lw=1.2)
ax.set(xlim=(0, 1), ylim=(0, 1.01), xlabel="1 − Specificity", ylabel="Sensitivity")
ax.grid(color=GRID, lw=0.8)
ax.legend(loc="lower right", fontsize=12, frameon=False, title="AUROC", title_fontsize=12, alignment="right")
fig.tight_layout()
fig.savefig(OUT / "roc_4lines.png", dpi=250)
plt.close(fig)

# 2. AUROC with 95% CI: 3 feature sets x 2 models
ci = pd.read_csv(RES / "metrics_bootstrap_ci.csv").query("metric == 'AUROC'").set_index("model")
fig, ax = plt.subplots(figsize=(6, 5.4))
sets = ["snapshot", "trajectory_noCr", "trajectory"]
for j, m in enumerate(["lr_spline", "lgbm"]):
    for i, s in enumerate(sets):
        r = ci.loc[f"{m}__{s}"]
        x = i + (j - 0.5) * 0.32
        ax.errorbar(x, r.estimate, yerr=[[r.estimate - r.ci_low], [r.ci_high - r.estimate]],
                    fmt="o" if m == "lgbm" else "s", ms=10, color=SET_COLOR[s], mfc=SET_COLOR[s] if m == "lgbm" else "white",
                    mew=2.2, elinewidth=2.2, capsize=0)
        dx = -0.09 if m == "lr_spline" else 0.09
        ax.text(x + dx, r.estimate, f"{r.estimate:.3f}", ha="right" if dx < 0 else "left", va="center",
                fontsize=12, color=INK)
ax.set_xticks(range(3), ["Snapshot", "Trajectory\nw/o Cr trend", "Trajectory"])
for t, s in zip(ax.get_xticklabels(), sets):
    t.set_color(INK)
ax.set(ylabel="AUROC (95% CI)", ylim=(0.70, 0.83), xlim=(-0.75, 2.75))
ax.grid(axis="y", color=GRID, lw=0.8)
ax.plot([], [], "s", ms=9, mfc="white", mec=INK2, mew=2, label="Spline LR")
ax.plot([], [], "o", ms=9, color=INK2, label="LightGBM")
ax.legend(loc="upper left", frameon=False, fontsize=12)
fig.tight_layout()
fig.savefig(OUT / "auroc_ci.png", dpi=250)
plt.close(fig)

# 3. SHAP top 10 (LightGBM, trajectory) with readable names and direction
shap = pd.read_csv(RES / "shap_importance_lgbm.csv").query("set == 'trajectory'").head(10)
LABEL = {
    "min_creatinine": ("Lowest creatinine", "low → ↑ risk"),
    "careunit_group": ("ICU type", "CVICU / CCU ↑"),
    "uo_ml_last6h": ("Urine output, last 6 h", "low → ↑ risk"),
    "med_loop_diuretic": ("Loop diuretic ordered", "yes → ↑ risk"),
    "med_vancomycin_iv": ("IV vancomycin ordered", "yes → ↑ risk"),
    "uo_ml_kg_hr_24h": ("Urine output, mL/kg/h", "low → ↑ risk"),
    "delta_creatinine": ("Creatinine change", "rising → ↑ risk"),
    "n_ph": ("No. of pH tests", "more → ↑ risk"),
    "min_hematocrit": ("Lowest hematocrit", "low → ↑ risk"),
    "delta_ph": ("pH change", "falling → ↑ risk"),
}
CR = {"min_creatinine", "delta_creatinine"}
t = shap.iloc[::-1]
fig, ax = plt.subplots(figsize=(8.6, 5.4))
colors = ["#f47230" if f in CR else "#257de0" for f in t.feature]
ax.barh(range(len(t)), t.mean_abs_shap, color=colors, height=0.62)
ax.set_yticks(range(len(t)), [LABEL[f][0] for f in t.feature], color=INK)
xmax = t.mean_abs_shap.max()
for i, f in enumerate(t.feature):
    ax.text(t.mean_abs_shap.iloc[i] + xmax * 0.02, i, LABEL[f][1], va="center", fontsize=12, color=INK2)
ax.set(xlim=(0, xmax * 1.55), xlabel="Mean |SHAP| (LightGBM, trajectory)")
ax.spines["left"].set_visible(False)
ax.tick_params(axis="y", length=0)
ax.grid(axis="x", color=GRID, lw=0.8)
ax.set_axisbelow(True)
from matplotlib.patches import Patch
ax.legend(handles=[Patch(color="#f47230", label="Creatinine"), Patch(color="#257de0", label="Other signals")],
          loc="lower right", frameon=False, fontsize=12)
fig.tight_layout()
fig.savefig(OUT / "shap_top10.png", dpi=250)
plt.close(fig)
print("saved to", OUT)
