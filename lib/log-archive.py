#!/usr/bin/env python3
"""Consolidate dated deployment logs without expiring yearly archives."""
import datetime as dt
import hashlib
import os
from pathlib import Path
import re
import tarfile
import tempfile

LOG_NAMES = ("deploy-ssh-auth.log", "deploy-fail2ban.log", "Initial_Bootstrap.log")
WEEK_NAME = re.compile(r"(\d{4}-\d{2}-\d{2})\.tar\.gz")
MONTH_NAME = re.compile(r"(\d{4})-(?:0[1-9]|1[0-2])\.tar\.gz")


def file_stamp(path):
    info = path.stat()
    return info.st_dev, info.st_ino, info.st_size, info.st_mtime_ns


def digest(stream):
    result = hashlib.sha256()
    for block in iter(lambda: stream.read(1024 * 1024), b""):
        result.update(block)
    return result.hexdigest()


def member_digest(archive, name):
    with archive.extractfile(name) as stream:
        return digest(stream)


def merge_archive(destination, paths):
    """Publish a verified combined archive before removing its input files."""
    destination.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    staged_inputs = []
    fd, temp_name = tempfile.mkstemp(dir=destination.parent, prefix=".building-")
    temporary = Path(temp_name)
    try:
        with os.fdopen(fd, "wb") as output:
            with tarfile.open(fileobj=output, mode="w:gz") as combined:
                previous_digests = {}
                if destination.exists():
                    with tarfile.open(destination, "r:gz") as previous:
                        for member in previous:
                            if not member.isfile() or "/" in member.name or member.name in previous_digests:
                                raise ValueError(f"Unexpected archive member: {member.name}")
                            previous_digests[member.name] = member_digest(previous, member)
                            with previous.extractfile(member) as stream:
                                combined.addfile(member, stream)
                for path in sorted(paths):
                    before = file_stamp(path)
                    with path.open("rb") as stream:
                        checksum = digest(stream)
                    name = path.name
                    if name in previous_digests and checksum != previous_digests[name]:
                        name = f"{name}.{checksum}"
                    if name not in previous_digests:
                        combined.add(path, arcname=name, recursive=False)
                        previous_digests[name] = checksum
                    staged_inputs.append((path, before))
            output.flush()
            os.fsync(output.fileno())
        with tarfile.open(temporary, "r:gz") as check:
            for name, checksum in previous_digests.items():
                if member_digest(check, name) != checksum:
                    raise ValueError(f"Archive verification failed: {destination.name}/{name}")
        temporary.replace(destination)
        if os.name == "posix":
            fd = os.open(destination.parent, os.O_RDONLY | os.O_DIRECTORY)
            try:
                os.fsync(fd)
            finally:
                os.close(fd)
        for path, before in staged_inputs:
            if file_stamp(path) == before:
                path.unlink()
    finally:
        temporary.unlink(missing_ok=True)


def archive_closed_periods(log_dir, archive_dir, today):
    current_week = today - dt.timedelta(days=today.weekday())
    weekly_dir = archive_dir / "weekly"
    monthly_dir = archive_dir / "monthly"
    weeks = {}
    for filename in LOG_NAMES:
        for path in log_dir.glob(f"{filename}-????????"):
            if path.is_symlink() or not path.is_file():
                continue
            try:
                day = dt.datetime.strptime(path.name[-8:], "%Y%m%d").date()
            except ValueError:
                continue
            week = day - dt.timedelta(days=day.weekday())
            if week < current_week:
                weeks.setdefault(week, []).append(path)

    for week, paths in sorted(weeks.items()):
        merge_archive(weekly_dir / f"{week}.tar.gz", paths)

    months = {}
    for path in weekly_dir.glob("*.tar.gz"):
        match = WEEK_NAME.fullmatch(path.name)
        if path.is_symlink() or not path.is_file() or match is None:
            continue
        week_end = dt.date.fromisoformat(match[1]) + dt.timedelta(days=6)
        if week_end < today.replace(day=1):
            months.setdefault(week_end.strftime("%Y-%m"), []).append(path)

    for month, paths in sorted(months.items()):
        merge_archive(monthly_dir / f"{month}.tar.gz", paths)

    years = {}
    for path in monthly_dir.glob("*.tar.gz"):
        match = MONTH_NAME.fullmatch(path.name)
        if path.is_symlink() or not path.is_file() or match is None:
            continue
        year = int(match[1])
        if year < today.year:
            years.setdefault(year, []).append(path)

    for year, paths in sorted(years.items()):
        merge_archive(archive_dir / "yearly" / f"{year}.tar.gz", paths)


if __name__ == "__main__":
    archive_closed_periods(Path("/var/log"), Path("/var/log/deploy-archive"), dt.date.today())
