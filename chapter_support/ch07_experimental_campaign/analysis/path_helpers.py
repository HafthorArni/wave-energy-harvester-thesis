"""Path helpers for chapter 7 analysis scripts.

The analysis scripts are stored under ``chapter_support/ch07_experimental_campaign``
while the cleaned experimental input data are stored once at repository root in
``experimental_data``.  These helpers discover that repository root by walking
upward from the running script, so the repository can be moved or renamed without
changing any paths in the scripts.
"""

from __future__ import annotations

from pathlib import Path

DATA_ROOT_NAME = "experimental_data"


def find_repository_root(start: Path) -> Path:
    """Return the nearest ancestor containing the root-level data folder."""
    start = Path(start).resolve()
    if start.is_file():
        start = start.parent

    searched = []
    for parent in (start, *start.parents):
        candidate = parent / DATA_ROOT_NAME
        searched.append(candidate)
        if candidate.is_dir():
            return parent

    searched_text = "\n  ".join(str(p) for p in searched)
    raise FileNotFoundError(
        f"Could not find the root-level '{DATA_ROOT_NAME}' folder.\n"
        f"Expected layout:\n"
        f"  <repository-root>/{DATA_ROOT_NAME}/\n"
        f"  <repository-root>/chapter_support/ch07_experimental_campaign/analysis/...\n\n"
        f"Searched:\n  {searched_text}"
    )


def experimental_data_dir(start: Path, *parts: str) -> Path:
    """Return the root-level experimental_data folder or a subfolder within it."""
    path = find_repository_root(start) / DATA_ROOT_NAME
    if parts:
        path = path.joinpath(*parts)
    return path.resolve()
