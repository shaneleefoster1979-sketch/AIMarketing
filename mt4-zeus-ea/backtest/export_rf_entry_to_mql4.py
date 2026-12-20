#!/usr/bin/env python3
"""
export_rf_entry_to_mql4.py

Exports the trained entry-only Random Forest (data/processed/
rf_entry_agent.joblib, see train_rf_entry_agent.py) to plain data
files ZeusAI_RFEntryTest.mq4 loads at OnInit() and reads with ordinary
FileReadString()/StringToDouble() calls -- the same FILE_COMMON
pattern this EA already uses for its state/equity files. A file-based
load was used instead of baking the forest into MQL4 array literals
(the DQN export's approach) because the forest, even after cutting
tree count to the point where depth stopped mattering (see
train_rf_entry_agent.py's model-size comment), is still ~84k tree
nodes -- far too many for a single inline array initializer to be a
good idea, whereas a plain text file loaded once at startup has no
such practical ceiling.

Three files, matching an sklearn RandomForestRegressor's tree_
internals directly:
  rf_entry_meta.csv  -- one line: n_trees,n_total_nodes,n_actions,n_features
  rf_entry_roots.csv -- n_trees lines: this tree's root node's GLOBAL index
  rf_entry_nodes.csv -- n_total_nodes lines: feature_idx,threshold,
                        left_child,right_child,leaf_value (feature_idx
                        == -1 marks a leaf; left/right are GLOBAL
                        indices, -1 if absent)

Predicting one action's reward = average, across all trees, of the
leaf value reached by walking: at each node, if x[feature_idx] <=
threshold go left else right, starting from that tree's root, stopping
at a leaf (feature_idx == -1). This is sklearn's own DecisionTree
traversal rule exactly (tree_.feature/threshold/children_left/
children_right/value), not an approximation of it.

Verification: re-implements that exact traversal in pure Python
reading ONLY the exported arrays (not the sklearn objects) and checks
it reproduces model.predict() bit-for-bit over random inputs, AND that
the resulting argmax-of-6-actions decision never differs -- the same
rigor the DQN export used (max abs diff + 0 argmax mismatches) before
anything was trusted enough to wire into an EA.
"""

from __future__ import annotations

import sys
from pathlib import Path

import joblib
import numpy as np

sys.path.insert(0, str(Path(__file__).parent))
from rf_entry_environment import N_FEATURES
from quota_environment_v6 import N_ENTRY_ACTIONS

MODEL_PATH = Path(__file__).parent / "data" / "processed" / "rf_entry_agent.joblib"
OUT_DIR = Path(__file__).parent / "data" / "processed"


def flatten_forest(model):
    """Returns (roots, feature, threshold, left, right, leaf_value) --
    all trees concatenated into one set of GLOBAL node arrays."""
    roots = []
    feature, threshold, left, right, leaf_value = [], [], [], [], []
    offset = 0
    for est in model.estimators_:
        t = est.tree_
        n = t.node_count
        roots.append(offset)
        for local in range(n):
            # sklearn's raw leaf sentinel for tree_.feature is -2
            # (TREE_UNDEFINED), NOT -1 (TREE_LEAF is the children_left/
            # children_right sentinel, a different constant) -- an
            # earlier version of this used -1 for both and silently
            # produced an infinite traversal loop (negative-index
            # wraparound kept walking past the "leaf" instead of
            # stopping). Normalized here to -1 as THIS export's own
            # leaf marker, consistently, so both the Python verifier
            # below and the MQL4 traversal only ever need to check one
            # sentinel value.
            f_raw   = int(t.feature[local])
            is_leaf = (f_raw == -2)
            feature.append(-1 if is_leaf else f_raw)
            threshold.append(float(t.threshold[local]) if not is_leaf else 0.0)
            lc = int(t.children_left[local])
            rc = int(t.children_right[local])
            left.append(lc + offset if lc != -1 else -1)
            right.append(rc + offset if rc != -1 else -1)
            leaf_value.append(float(t.value[local][0][0]) if is_leaf else 0.0)
        offset += n
    return roots, feature, threshold, left, right, leaf_value


def predict_from_arrays(roots, feature, threshold, left, right, leaf_value, X: np.ndarray) -> np.ndarray:
    """Pure-Python re-implementation of the forest's predict(), reading
    ONLY the flattened arrays -- exactly what the MQL4 traversal will
    do. Used purely to VERIFY the export, not used by the EA itself."""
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
    n_cols = N_ENTRY_ACTIONS + N_FEATURES
    X = rng.normal(size=(n_checks, n_cols)).astype(np.float64)
    # action one-hot columns should look like one-hot, not arbitrary
    # floats, since that's the only distribution the model ever saw --
    # keep the check honest to the actual input domain.
    action_cols = rng.integers(0, N_ENTRY_ACTIONS, size=n_checks)
    X[:, :N_ENTRY_ACTIONS] = 0.0
    X[np.arange(n_checks), action_cols] = 1.0

    sk_pred = model.predict(X)
    my_pred = predict_from_arrays(roots, feature, threshold, left, right, leaf_value, X)
    max_abs_diff = np.max(np.abs(sk_pred - my_pred))
    print(f"  verify: max abs diff over {n_checks} random rows = {max_abs_diff:.3e}")
    if max_abs_diff > 1e-9:
        raise RuntimeError("Export verification FAILED -- flattened arrays do not reproduce sklearn predict()")

    # Decision-level check: for n_checks synthetic decision points (random
    # feature vectors), argmax over the 6 actions must match between
    # sklearn's predict() and the flattened-array traversal.
    n_points = 200
    feat = rng.normal(size=(n_points, N_FEATURES)).astype(np.float64)
    mismatches = 0
    for p in range(n_points):
        rows = np.zeros((N_ENTRY_ACTIONS, n_cols), dtype=np.float64)
        for a in range(N_ENTRY_ACTIONS):
            rows[a, a] = 1.0
            rows[a, N_ENTRY_ACTIONS:] = feat[p]
        sk_best = int(np.argmax(model.predict(rows)))
        my_best = int(np.argmax(predict_from_arrays(roots, feature, threshold, left, right, leaf_value, rows)))
        if sk_best != my_best:
            mismatches += 1
    print(f"  verify: argmax decision mismatches over {n_points} synthetic points = {mismatches}")
    if mismatches != 0:
        raise RuntimeError("Export verification FAILED -- argmax decisions differ between sklearn and flattened arrays")


def write_files(roots, feature, threshold, left, right, leaf_value) -> None:
    n_trees = len(roots)
    n_nodes = len(feature)

    meta_path = OUT_DIR / "rf_entry_meta.csv"
    with open(meta_path, "w") as f:
        f.write(f"{n_trees},{n_nodes},{N_ENTRY_ACTIONS},{N_FEATURES}\n")

    roots_path = OUT_DIR / "rf_entry_roots.csv"
    with open(roots_path, "w") as f:
        for r in roots:
            f.write(f"{r}\n")

    # Fixed-point, never scientific notation -- repr() on a small float
    # (several node thresholds/leaf values are as small as 1e-17, true
    # split-boundary noise, but plenty are meaningfully small at ~1e-5,
    # e.g. a dd_gap or log_eq feature comparison) produces strings like
    # "6.008660056977533e-05". MQL4's StringToDouble() does not reliably
    # parse exponential notation -- it stops at the 'e' and returns a
    # value off by orders of magnitude, silently corrupting that node's
    # split. 12 decimal places preserves meaningful precision down to
    # dd_gap/pace/log_eq's real scale while rounding the ~1e-17 noise
    # values to a harmless 0.0.
    nodes_path = OUT_DIR / "rf_entry_nodes.csv"
    with open(nodes_path, "w") as f:
        for i in range(n_nodes):
            f.write(f"{feature[i]},{threshold[i]:.12f},{left[i]},{right[i]},{leaf_value[i]:.12f}\n")

    for p in (meta_path, roots_path, nodes_path):
        print(f"  wrote {p} ({p.stat().st_size / 1e6:.2f} MB)")

    # Guard against this exact bug recurring silently -- MQL4's
    # StringToDouble() can't parse scientific notation, so verify the
    # file we just wrote never contains an 'e' exponent.
    with open(nodes_path) as f:
        for lineno, line in enumerate(f, 1):
            if "e" in line.lower():
                raise RuntimeError(f"{nodes_path}:{lineno} contains scientific notation: {line!r}")
    print("  verified: no scientific notation in rf_entry_nodes.csv")


def reload_from_files() -> tuple:
    """Reads the just-written files back exactly as strings (the same
    round-trip MQL4's FileReadString()/StringToDouble() will do) and
    returns the resulting arrays -- used to re-verify that truncating
    to 12 decimal places didn't change any node's split or leaf value
    enough to matter."""
    with open(OUT_DIR / "rf_entry_roots.csv") as f:
        roots = [int(line.strip()) for line in f]
    feature, threshold, left, right, leaf_value = [], [], [], [], []
    with open(OUT_DIR / "rf_entry_nodes.csv") as f:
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

    print("Verifying export fidelity against sklearn predict() (in-memory, full precision)...")
    verify(model, roots, feature, threshold, left, right, leaf_value)

    print("Writing MT4 data files...")
    write_files(roots, feature, threshold, left, right, leaf_value)

    print("Re-verifying against the ACTUAL WRITTEN FILES, round-tripped through text "
          "(the same parse MQL4 will do) -- catches any precision loss from the 12-decimal truncation...")
    r_roots, r_feature, r_threshold, r_left, r_right, r_leaf_value = reload_from_files()
    verify(model, r_roots, r_feature, r_threshold, r_left, r_right, r_leaf_value)
    print("\nCopy rf_entry_meta.csv, rf_entry_roots.csv, rf_entry_nodes.csv into")
    print("MT4's Files\\Common\\Files folder (FILE_COMMON) before running ZeusAI_RFEntryTest.mq4.")
