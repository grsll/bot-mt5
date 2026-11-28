"""Signal Aggregator: resolves per-bar conflicts deterministically."""

from __future__ import annotations

from typing import Dict, List

from quant_stack_v6.strategies.playbooks import SignalCandidate


def aggregate_signals(
    candidates: List[SignalCandidate],
    allowed_playbooks: tuple[str, ...] | None = None,
) -> List[SignalCandidate]:
    """Filter to allowed playbooks and emit at most one highest-priority signal per bar.

    If BUY and SELL trigger simultaneously on the exact same M15 bar, both are cancelled
    to prevent conflicting directional theses.
    """
    by_bar: Dict[int, List[SignalCandidate]] = {}
    for c in candidates:
        if allowed_playbooks is not None and c.playbook not in allowed_playbooks:
            continue
        by_bar.setdefault(c.bar_idx, []).append(c)

    selected: List[SignalCandidate] = []
    for idx in sorted(by_bar.keys()):
        group = by_bar[idx]
        dirs = {c.direction for c in group}
        if len(dirs) > 1:
            # Directional conflict on same bar -> reject both
            continue
        group.sort(key=lambda c: (c.priority, c.planned_rr), reverse=True)
        selected.append(group[0])
    return selected
