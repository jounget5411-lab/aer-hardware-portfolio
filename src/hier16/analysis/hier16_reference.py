#!/usr/bin/env python3
"""Independent radix-16 hierarchical-bitmap reference model.

The model is intentionally separate from the RTL traversal implementation.  It
builds masks directly from (y, x) coordinates, emits the specified DFS stream,
decodes that stream back to pixels, and writes exact comparison counts for
64x64, 256x256, and 1024x1024.
"""

from __future__ import annotations

import argparse
import csv
import math
import random
from pathlib import Path
from typing import Iterable


Coord = tuple[int, int]
NodeKey = tuple[int, int]  # (level, index within that level)


def depth_for_side(side: int) -> int:
    if side < 4:
        raise ValueError("side must be at least 4")
    depth = 0
    value = side
    while value > 1 and value % 4 == 0:
        value //= 4
        depth += 1
    if value != 1:
        raise ValueError(f"side={side} is not an integer power of four")
    return depth


def child_digit(y: int, x: int, level: int, depth: int) -> int:
    """Return row-major 4x4 child number for one hierarchy level."""

    shift = 2 * (depth - 1 - level)
    return (((y >> shift) & 0b11) << 2) | ((x >> shift) & 0b11)


def build_masks(side: int, coordinates: Iterable[Coord]) -> tuple[dict[NodeKey, int], set[Coord]]:
    depth = depth_for_side(side)
    unique = set(coordinates)
    masks: dict[NodeKey, int] = {}

    for y, x in unique:
        if not (0 <= y < side and 0 <= x < side):
            raise ValueError(f"coordinate {(y, x)} is outside {side}x{side}")

        node_index = 0
        for level in range(depth):
            child = child_digit(y, x, level, depth)
            key = (level, node_index)
            masks[key] = masks.get(key, 0) | (1 << child)
            node_index = (node_index << 4) | child

    return masks, unique


def encode_dfs(masks: dict[NodeKey, int], depth: int) -> list[int]:
    """Emit nonzero node masks in lowest-child-first DFS preorder."""

    if not masks:
        return []

    words: list[int] = []

    def walk(level: int, node_index: int) -> None:
        mask = masks[(level, node_index)]
        if mask == 0:
            raise AssertionError("an active path produced a zero node")
        words.append(mask)
        if level < depth - 1:
            for child in range(16):
                if mask & (1 << child):
                    walk(level + 1, (node_index << 4) | child)

    walk(0, 0)
    return words


def encode_stack_machine(masks: dict[NodeKey, int], depth: int) -> list[int]:
    """Iterative oracle matching the RTL's remaining-mask DFS stack."""

    if not masks:
        return []

    remaining = [0] * depth
    parent = [0] * depth
    level = 0
    node_index = 0
    words: list[int] = []

    while True:
        mask = masks[(level, node_index)]
        if mask == 0:
            raise AssertionError("stack machine requested a zero node")
        words.append(mask)

        if level < depth - 1:
            child = (mask & -mask).bit_length() - 1
            remaining[level] = mask & ~(1 << child)
            parent[level] = node_index
            for deeper in range(level + 1, depth):
                remaining[deeper] = 0
            level += 1
            node_index = (node_index << 4) | child
            continue

        pop_level = next(
            (candidate for candidate in range(depth - 1, -1, -1)
             if remaining[candidate]),
            None,
        )
        if pop_level is None:
            break

        pop_mask = remaining[pop_level]
        child = (pop_mask & -pop_mask).bit_length() - 1
        remaining[pop_level] &= ~(1 << child)
        for deeper in range(pop_level + 1, depth):
            remaining[deeper] = 0
        level = pop_level + 1
        node_index = (parent[pop_level] << 4) | child

    return words


def path_to_coord(path_code: int, depth: int) -> Coord:
    y = 0
    x = 0
    for level in range(depth):
        shift = 4 * (depth - 1 - level)
        digit = (path_code >> shift) & 0xF
        y = (y << 2) | (digit >> 2)
        x = (x << 2) | (digit & 0x3)
    return y, x


def decode_dfs(words: Iterable[int], depth: int) -> set[Coord]:
    words = list(words)
    if not words:
        return set()

    stack: list[NodeKey] = [(0, 0)]
    decoded: set[Coord] = set()

    for position, mask in enumerate(words):
        if not stack:
            raise AssertionError(f"decoder stack underflow at word {position}")
        if mask == 0:
            raise AssertionError(f"zero word at position {position}")

        level, node_index = stack.pop()
        if level < depth - 1:
            for child in range(15, -1, -1):
                if mask & (1 << child):
                    stack.append((level + 1, (node_index << 4) | child))
        else:
            for child in range(16):
                if mask & (1 << child):
                    decoded.add(path_to_coord((node_index << 4) | child, depth))

    if stack:
        raise AssertionError(f"stream ended with {len(stack)} unvisited descriptors")
    return decoded


def full_word_count(depth: int) -> int:
    return (16**depth - 1) // 15


def aligned_square(side_length: int) -> set[Coord]:
    return {(y, x) for y in range(side_length) for x in range(side_length)}


def make_patterns(side: int, seed: int) -> list[tuple[str, set[Coord] | None]]:
    patterns: list[tuple[str, set[Coord] | None]] = [
        ("empty", set()),
        ("single_topleft", {(0, 0)}),
        ("single_bottomright", {(side - 1, side - 1)}),
        (
            "three_root_paths",
            {(0, 0), (0, side // 4), (side // 4, 0)},
        ),
        ("aligned_4x4", aligned_square(4)),
        ("aligned_16x16", aligned_square(16)),
        ("one_row", {(side // 2, x) for x in range(side)}),
        ("one_column", {(y, side // 2) for y in range(side)}),
        ("diagonal", {(i, i) for i in range(side)}),
    ]

    if side >= 64:
        patterns.append(("aligned_64x64", aligned_square(64)))

    rng = random.Random(seed + side)
    random_count = min(1024, side * side // 4)
    positions = rng.sample(range(side * side), random_count)
    patterns.append(
        ("random_unique", {(p // side, p % side) for p in positions})
    )

    # Keep this genuinely local at every target size.  In particular, using a
    # 64x64 cluster inside a 64x64 frame would merely duplicate the uniform
    # full-frame case and would not test locality.
    cluster_side = min(64, max(4, side // 2))
    cluster_population = cluster_side * cluster_side
    cluster_count = min(1024, cluster_population)
    cluster_positions = rng.sample(range(cluster_population), cluster_count)
    patterns.append(
        (
            "clustered_unique",
            {(p // cluster_side, p % cluster_side) for p in cluster_positions},
        )
    )

    # None means use the exact closed form rather than materializing 1M pixels.
    patterns.append(("full", None))
    return patterns


def verify_and_measure(side: int, seed: int) -> list[dict[str, int | float | str]]:
    depth = depth_for_side(side)
    address_bits = 2 * int(math.log2(side))
    raw_bits = side * side
    rows: list[dict[str, int | float | str]] = []

    for pattern, coordinates in make_patterns(side, seed):
        if coordinates is None:
            events = raw_bits
            words = full_word_count(depth)
        else:
            masks, unique = build_masks(side, coordinates)
            stream = encode_dfs(masks, depth)
            stack_stream = encode_stack_machine(masks, depth)
            decoded = decode_dfs(stream, depth)

            if stack_stream != stream:
                raise AssertionError(f"{side} {pattern}: recursive/stack streams differ")
            if decoded != unique:
                missing = len(unique - decoded)
                extra = len(decoded - unique)
                raise AssertionError(
                    f"{side} {pattern}: decode mismatch, missing={missing} extra={extra}"
                )
            if len(stream) != len(masks):
                raise AssertionError(
                    f"{side} {pattern}: stream={len(stream)} masks={len(masks)}"
                )

            events = len(unique)
            words = len(stream)

        if pattern == "three_root_paths" and words != 3 * depth - 2:
            raise AssertionError(
                f"{side}: three_root_paths={words}, expected={3 * depth - 2}"
            )
        if pattern == "full" and words != full_word_count(depth):
            raise AssertionError("full word-count formula failed")

        flat_logical_bits = events * address_bits
        rows.append(
            {
                "side": side,
                "depth": depth,
                "pattern": pattern,
                "events": events,
                "hier_words": words,
                "hier_bits": 16 * words,
                "hier_payload_cycles_16": words,
                "hier_projected_start_to_last_l1": (words + 1) if words else 0,
                "hier_events_per_payload_cycle": round(events / words, 8)
                if words
                else 0.0,
                "flat_address_bits": address_bits,
                "flat_logical_bits": flat_logical_bits,
                "flat_packed_cycles_16": (flat_logical_bits + 15) // 16,
                "flat_event_aligned_cycles_16": events
                * ((address_bits + 15) // 16),
                "raw_frame_bits": raw_bits,
                "raw_frame_cycles_16": raw_bits // 16,
                "hier_to_raw_ratio": round((16 * words) / raw_bits, 8),
            }
        )

    return rows


def write_csv(rows: list[dict[str, int | float | str]], output: Path) -> None:
    output.parent.mkdir(parents=True, exist_ok=True)
    with output.open("w", newline="", encoding="utf-8") as handle:
        writer = csv.DictWriter(handle, fieldnames=list(rows[0]))
        writer.writeheader()
        writer.writerows(rows)


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--seed", type=int, default=20260822)
    parser.add_argument(
        "--output",
        type=Path,
        default=Path(__file__).resolve().parents[1]
        / "results"
        / "hier16_reference_results.csv",
    )
    args = parser.parse_args()

    rows: list[dict[str, int | float | str]] = []
    for side in (64, 256, 1024):
        rows.extend(verify_and_measure(side, args.seed))

    write_csv(rows, args.output)

    print(f"verified {len(rows)} exact cases")
    print(f"wrote {args.output}")
    print("dense checks:")
    for side in (64, 256, 1024):
        depth = depth_for_side(side)
        words = full_word_count(depth)
        print(
            f"  {side}x{side}: depth={depth}, words={words:,}, "
            f"bits={16 * words:,}, raw overhead={(16 * words / (side * side) - 1):.4%}"
        )


if __name__ == "__main__":
    main()
