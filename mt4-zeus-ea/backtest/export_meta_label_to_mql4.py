#!/usr/bin/env python3
"""
export_meta_label_to_mql4.py

Exports the trained meta-labeling classifier (data/processed/
meta_label_agent.joblib, see train_meta_label_agent.py) to plain data
files ZeusAI_MetaLabelTest.mq4 loads at OnInit(), same FILE_COMMON
pattern as export_rf_entry_to_mql4.py (and the same reasons: no inline
MQL4 array literals, verified bit-for-bit against sklearn before
anything is trusted). This forest is much smaller (200 trees,
max_depth=6, ~2,300 total nodes -- the meta-labeling dataset only has
175 signals total) so the files are tiny compared to the RF entry
export, but the pattern is kept identical for consistency and because
it's already proven correct.

Key difference from export_rf_entry_to_mql4.py: this is a BINARY
CLASSIFIER, not a regressor over 6 actions. Each leaf's tree_.value is
already a normalized [P(class=0), P(class=1)] pair (sklearn's own
per-leaf class distribution) -- only P(class=1) ("this signal will be
profitable") is exported as the leaf's scalar value; the forest's
P(win) is the mean of that single value across all trees, exactly
mirroring sklearn's own RandomForestClassifier.predict_proba(). No
per-action one-hot columns are needed either -- there's only one
decision (take/skip), not six.

Same leaf-sentinel fix as the RF entry export: sklearn's tree_.feature
uses -2 (TREE_UNDEFINED) for a leaf, not -1 (TREE_LEAF, the
children_left/children_right sentinel) -- normalized to -1
consistently in this export's own format.
"""

from __future__ import annotations

import sys
from pathlib import Path

import joblib
import numpy as np

sys.path.insert(0, str(Path(__file__).parent))
from meta_label_environment import FEATURE_NAMES

MODEL_PATH = Path(__file__).parent / "data" / "processed" / "meta_label_agent.joblib"
OUT_DIR = Path(__file__).parent / "data" / "processed"


def flatten_forest(model):
    roots = []
    feature, threshold, left, right, leaf_value = [], [], [], [], []
    offset = 0
    for est in model.estimators_:
        t = est.tree_
        n = t.node_count
        roots.append(offset)
        for local in range(n):
            f_raw = int(t.feature[local])
            is_leaf = (f_raw == -2)
            feature.append(-1 if is_leaf else f_raw)
            threshold.append(float(t.threshold[local]) if not is_leaf else 0.0)
            lc = int(t.children_left[local])
            rc = int(t.children_right[local])
            left.append(lc + offset if lc != -1 else -1)
            right.append(rc + offset if rc != -1 else -1)
            # value[local] is [[P(class=0), P(class=1)]] -- export only
            # P(class=1), the "this signal wins" probability.
            leaf_value.append(float(t.value[local][0][1]) if is_leaf else 0.0)
        offset += n
    return roots, feature, threshold, left, right, leaf_value


def predict_from_arrays(roots, feature, threshold, left, right, leaf_value, X: np.ndarray) -> np.ndarray:
    n_trees = len(roots)
    out = np.zeros(X.shape[0], dtype=np.float64)
    for row_i in range(X.shape[0]):
        x = X[row_i]
        total = 0.0
        for t in range(n_trees):
            node = roots[t]
            while feature[node] != -1:
                node = left[node] if x[feature[node]] <= threshold[node] else right[node]
            total += leaf_value[node]
        out[row_i] = total / n_trees
    return out


def verify(model, roots, feature, threshold, left, right, leaf_value, n_checks: int = 500) -> None:
    rng = np.random.default_rng(0)
    n_cols = len(FEATURE_NAMES)
    X = rng.normal(size=(n_checks, n_cols)).astype(np.float64)
    X[:, 0] *= 100.0   # cci_value scale
    X[:, 1] = rng.choice([-1.0, 0.0, 1.0], size=n_checks)  # rc_now is a sign
    X[:, 2] *= 10.0    # jerk_now scale
    X[:, 3] *= 0.02    # h4_dist is a small fractional distance from an MA

    sk_proba = model.predict_proba(X)[:, 1]
    my_proba = predict_from_arrays(roots, feature, threshold, left, right, leaf_value, X)
    max_abs_diff = np.max(np.abs(sk_proba - my_proba))
    print(f"  verify: max abs diff over {n_checks} random rows = {max_abs_diff:.3e}")
    if max_abs_diff > 1e-9:
        raise RuntimeError("Export verification FAILED -- flattened arrays do not reproduce sklearn predict_proba()")

    sk_take = (sk_proba >= 0.5)
    my_take = (my_proba >= 0.5)
    mismatches = int(np.sum(sk_take != my_take))
    print(f"  verify: take/skip decision mismatches over {n_checks} rows (threshold=0.5) = {mismatches}")
    if mismatches != 0:
        raise RuntimeError("Export verification FAILED -- take/skip decisions differ between sklearn and flattened arrays")


def write_files(roots, feature, threshold, left, right, leaf_value) -> None:
    n_trees = len(roots)
    n_nodes = len(feature)

    meta_path = OUT_DIR / "meta_label_meta.csv"
    with open(meta_path, "w") as f:
        f.write(f"{n_trees},{n_nodes},{len(FEATURE_NAMES)}\n")

    roots_path = OUT_DIR / "meta_label_roots.csv"
    with open(roots_path, "w") as f:
        for r in roots:
            f.write(f"{r}\n")

    nodes_path = OUT_DIR / "meta_label_nodes.csv"
    with open(nodes_path, "w") as f:
        for i in range(n_nodes):
            f.write(f"{feature[i]},{threshold[i]:.12f},{left[i]},{right[i]},{leaf_value[i]:.12f}\n")

    with open(nodes_path) as f:
        for lineno, line in enumerate(f, 1):
            if "e" in line.lower():
                raise RuntimeError(f"{nodes_path}:{lineno} contains scientific notation: {line!r}")
    print("  verified: no scientific notation in meta_label_nodes.csv")

    for p in (meta_path, roots_path, nodes_path):
        print(f"  wrote {p} ({p.stat().st_size / 1e6:.3f} MB)")


def reload_from_files() -> tuple:
    with open(OUT_DIR / "meta_label_roots.csv") as f:
        roots = [int(line.strip()) for line in f]
    feature, threshold, left, right, leaf_value = [], [], [], [], []
    with open(OUT_DIR / "meta_label_nodes.csv") as f:
        for line in f:
            parts = line.strip().split(",")
            feature.append(int(parts[0]))
            threshold.append(float(parts[1]))
            left.append(int(parts[2]))
            right.append(int(parts[3]))
            leaf_value.append(float(parts[4]))
    return roots, feature, threshold, left, right, leaf_value


if __name__ == "__main__":
    print(f"Loading {MODEL_PATH} ...")
    model = joblib.load(MODEL_PATH)
    print(f"  {len(model.estimators_)} trees, {sum(e.tree_.node_count for e in model.estimators_)} total nodes")

    roots, feature, threshold, left, right, leaf_value = flatten_forest(model)

    print("Verifying export fidelity against sklearn predict_proba() (in-memory, full precision)...")
    verify(model, roots, feature, threshold, left, right, leaf_value)

    print("Writing MT4 data files...")
    write_files(roots, feature, threshold, left, right, leaf_value)

    print("Re-verifying against the ACTUAL WRITTEN FILES, round-tripped through text "
          "(the same parse MQL4 will do)...")
    r_roots, r_feature, r_threshold, r_left, r_right, r_leaf_value = reload_from_files()
    verify(model, r_roots, r_feature, r_threshold, r_left, r_right, r_leaf_value)

    print("\nCopy meta_label_meta.csv, meta_label_roots.csv, meta_label_nodes.csv into")
    print("MT4's Files\\Common\\Files folder (FILE_COMMON) before running ZeusAI_MetaLabelTest.mq4.")
