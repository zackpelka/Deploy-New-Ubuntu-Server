"""Exercise archive transitions and failure recovery with disposable logs."""
import datetime as dt
from pathlib import Path
import runpy
import tarfile
import tempfile
from unittest.mock import patch

archive_closed_periods = runpy.run_path(
    str(Path(__file__).resolve().parents[1] / "lib" / "log-archive.py")
)["archive_closed_periods"]


def contents(path):
    with tarfile.open(path, "r:gz") as archive:
        return {member.name: archive.extractfile(member).read() for member in archive}


with tempfile.TemporaryDirectory() as temporary:
    logs = Path(temporary)
    archives = logs / "deploy-archive"
    first = logs / "deploy-ssh-auth.log-20260220"
    late = logs / "deploy-fail2ban.log-20260221"
    boundary = logs / "Initial_Bootstrap.log-20260228"
    untouched = logs / "other.log-20260220"
    first.write_bytes(b"first login")
    boundary.write_bytes(b"week ends in March")
    untouched.write_bytes(b"unmanaged")
    archive_closed_periods(logs, archives, dt.date(2026, 2, 23))
    week = archives / "weekly" / "2026-02-16.tar.gz"
    assert contents(week) == {first.name: b"first login"}
    assert not first.exists() and boundary.exists() and untouched.exists()

    late.write_bytes(b"late record")
    first.write_bytes(b"second version of the dated log")
    archive_closed_periods(logs, archives, dt.date(2026, 2, 24))
    weekly_contents = contents(week)
    assert weekly_contents[first.name] == b"first login"
    assert weekly_contents[late.name] == b"late record"
    assert b"second version of the dated log" in weekly_contents.values()
    assert not late.exists() and not first.exists()

    archive_closed_periods(logs, archives, dt.date(2026, 3, 2))
    month = archives / "monthly" / "2026-02.tar.gz"
    assert set(contents(month)) == {week.name}
    assert not week.exists() and not boundary.exists()
    assert (archives / "weekly" / "2026-02-23.tar.gz").is_file()

    # A publication failure must leave the source in place.
    first.write_bytes(b"retain on failure")
    with patch.object(Path, "replace", side_effect=OSError("simulated failure")):
        try:
            archive_closed_periods(logs, archives, dt.date(2026, 3, 3))
        except OSError:
            pass
        else:
            raise AssertionError("Expected publication failure")
    assert first.read_bytes() == b"retain on failure"
    assert set(contents(month)) == {week.name}

    # The yearly job keeps every month intact and leaves the active year alone.
    first.unlink()  # Discard the retained failure fixture before the next scenario.
    february = month.read_bytes()
    january_log = logs / "deploy-fail2ban.log-20260105"
    january_log.write_bytes(b"January")
    active_year = logs / "deploy-ssh-auth.log-20270104"
    active_year.write_bytes(b"current year")
    archive_closed_periods(logs, archives, dt.date(2027, 1, 4))
    annual = archives / "yearly" / "2026.tar.gz"
    yearly_contents = contents(annual)
    assert yearly_contents["2026-02.tar.gz"] == february
    assert {"2026-01.tar.gz", "2026-02.tar.gz", "2026-03.tar.gz"} <= set(yearly_contents)
    assert not month.exists() and active_year.exists()
    archive_closed_periods(logs, archives, dt.date(2027, 1, 5))
    assert contents(annual) == yearly_contents
print("PASS: weekly, monthly and yearly archive contents, boundaries, and failure recovery")
