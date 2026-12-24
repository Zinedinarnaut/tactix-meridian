"""Read the local Apple development team without embedding it in source."""
import os
from pathlib import Path
import re


def signing_team():
    override = os.environ.get("ATLAS_IOS_TEAM")
    local = Path(__file__).resolve().parents[2] / ".private" / "ios-team.txt"
    team = override if override is not None else (local.read_text().strip() if local.is_file() else "")
    if team and not re.fullmatch(r"[A-Z0-9]{10}", team):
        raise ValueError("ATLAS_IOS_TEAM must be a 10-character Apple team identifier.")
    return team
