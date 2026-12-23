"""Read-only Git and forge snapshot for NotchWork."""
import concurrent.futures
import datetime as dt
import json
import os
from pathlib import Path
import re
import subprocess
import tempfile
from urllib.parse import quote, urlsplit

HOME = Path(os.environ.get("NOTCH_HOME", "~/Documents/个人工作台")).expanduser()
DEFAULTS = ["Work", "IdeaProjects", "PycharmProjects", "darvis-worktrees",
            "ZCodeProject", "workplace", "linky_workspaces", ".codex/worktrees"]
SKIP = {"node_modules", "target", "build", "dist", "vendor", "__pycache__", "Pods"}
HOST = "git.kingdee.com"


def run(*args):
    p = subprocess.run(args, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                       stdin=subprocess.DEVNULL, timeout=45, check=True,
                       env=dict(os.environ, GIT_OPTIONAL_LOCKS="0", GIT_TERMINAL_PROMPT="0",
                                GH_PROMPT_DISABLED="1"))
    return p.stdout.decode("utf8", "replace")


def discover(roots, warnings):
    found = set()
    for root in roots:
        root = Path(root).expanduser().resolve()
        if not root.is_dir():
            continue
        for d, dirs, files in os.walk(root, onerror=lambda e: warnings.append(f"无法读取 {e.filename}")):
            path = Path(d)
            if ".git" in dirs or ".git" in files:
                found.add(path)
                dirs.clear()
                continue
            dirs[:] = [x for x in dirs if not x.startswith(".") and x not in SKIP
                       and path / x != Path.home() / "Work/Project/repository"
                       and len(path.parts) - len(root.parts) < 8]
    return found


def git(path, *args):
    return run("git", "-C", str(path), *args)


def identity(remote, common):
    if not remote:
        return str(common)
    if "://" not in remote:
        remote = re.sub(r"^([^/:]+):", r"ssh://\1/", remote)
    u = urlsplit(remote)
    if not u.hostname:
        return str(common)
    return u.hostname + (f":{u.port}" if u.port else "") + u.path.rstrip("/").removesuffix(".git")


def scan(path):
    common = (path / git(path, "rev-parse", "--git-common-dir").strip()).resolve()
    remote = git(path, "remote", "get-url", "origin").strip() if "origin" in git(path, "remote").splitlines() else ""
    repo = identity(remote, common)
    branch = git(path, "branch", "--show-current").strip() or "HEAD"
    rows = []
    status = git(path, "status", "--porcelain=v1", "-z", "-uall", "--no-renames")
    for item in status.split("\0"):
        if not item:
            continue
        name = item[3:]
        try:
            stamp = dt.datetime.fromtimestamp((path / name).lstat().st_mtime).isoformat(timespec="seconds")
        except OSError:
            stamp = ""
        rows.append(dict(kind="dirty", repo=repo, title=name, ref=item[:2].strip(),
                         branch=branch, path=str(path), time=stamp))
    return common, repo, rows, branch


def commits(path, repo, detached=False):
    refs = ["HEAD"] if detached else ["--branches"]
    raw = git(path, "log", "--source", "--format=%H%x00%ct%x00%S%x00%s", *refs, "--not", "--remotes")
    for line in raw.split("\n"):
        if line:
            sha, ts, branch, title = line.split("\0", 3)
            yield dict(kind="ahead", repo=repo, title=title, ref=sha, path=str(path),
                       branch=branch, time=dt.datetime.fromtimestamp(int(ts)).isoformat())


def daily_commits(path, repo, day):
    # Include pushed work and refs retained after branch deletion or rebase.
    email = git(path, "config", "user.email").strip().casefold()
    if not email:
        raise ValueError("missing Git email")
    end = day + dt.timedelta(days=1)
    raw = git(path, "log", "--all", "--no-merges", "--source",
              "--since=" + day.isoformat(), "--before=" + end.isoformat(),
              "--format=%H%x00%ct%x00%ae%x00%S%x00%s")
    for line in raw.split("\n"):
        if line:
            sha, ts, author, branch, title = line.split("\0", 4)
            stamp = dt.datetime.fromtimestamp(int(ts))
            if day <= stamp < end and author.casefold() == email:
                yield dict(kind="commit", repo=repo, title=title, ref=sha,
                           branch=branch, time=stamp.isoformat())


def collect_daily(groups, day, warnings):
    by_sha = {}
    for path, repo in groups.values():
        try:
            for row in daily_commits(path, repo, day):
                by_sha.setdefault(row["ref"], row)
        except (OSError, subprocess.SubprocessError, ValueError):
            warnings.append(f"无法统计本人提交，请检查 Git 邮箱和仓库 · {path}")
    return sorted(by_sha.values(), key=lambda row: row["time"], reverse=True)


def local(paths, warnings, groups=None):
    rows, readable = [], 0
    if groups is None:
        groups = {}
    with concurrent.futures.ThreadPoolExecutor(4) as pool:
        jobs = {p: pool.submit(scan, p) for p in sorted(paths)}
        for path, job in jobs.items():
            try:
                common, repo, changes, branch = job.result()
                readable += 1
                rows.extend(changes)
                groups.setdefault(common, (path, repo))
                if branch == "HEAD":
                    rows.extend(commits(path, repo, True))
            except (OSError, subprocess.SubprocessError, ValueError):
                warnings.append(f"工作树不可读或超时 · {path}")
    for path, repo in groups.values():
        try:
            rows.extend(commits(path, repo))
        except (OSError, subprocess.SubprocessError, ValueError):
            warnings.append(f"无法统计提交 · {path}")
    return rows, {repo for _, repo in groups.values()}, readable


def cloud(source, merged, day):
    if source == "github.com":
        author = run("gh", "api", "--hostname", source, "user", "--jq", ".login").strip()
        if not author:
            raise ValueError()
    for page in range(1, 101):
        if source == HOST:
            query = "scope=created_by_me&state=" + ("merged" if merged else "opened")
            if merged:
                query += "&updated_after=" + quote(day.astimezone().isoformat())
            result = json.loads(run("glab", "api", "--hostname", HOST,
                                    f"merge_requests?{query}&per_page=100&page={page}"))
        else:
            term = "is:merged merged:>=" + day.astimezone().isoformat() if merged else "is:open"
            query = quote(f"is:pr author:{author} " + term)
            data = json.loads(run("gh", "api", "--hostname", "github.com",
                                  f"search/issues?q={query}&per_page=100&page={page}"))
            if data["incomplete_results"]:
                raise ValueError()
            result = data["items"]
        if not isinstance(result, list):
            raise ValueError()
        for mr in result:
            if source == HOST:
                url = mr["web_url"]
                repo = url.split("/-/merge_requests/")[0].split("/merge_requests/")[0]
                ref = "!" + str(mr["iid"])
                target = mr["target_branch"]
                branch = mr["source_branch"] + " → " + mr["target_branch"]
                stamp = mr["merged_at"] if merged else mr["updated_at"]
            else:
                url = mr["html_url"]
                repo, ref, branch = url.split("/pull/")[0], "#" + str(mr["number"]), ""
                stamp = mr["pull_request"]["merged_at"] if merged else mr["updated_at"]
            date = dt.datetime.fromisoformat(stamp.replace("Z", "+00:00")).astimezone()
            if merged and date.date() != day.date():
                continue
            if source == "github.com":
                target = None
                try:
                    endpoint = f"repos/{urlsplit(repo).path.strip('/')}/pulls/{mr['number']}"
                    target = run("gh", "api", "--hostname", source, endpoint,
                                 "--jq", ".base.ref").strip() or None
                except (OSError, subprocess.SubprocessError):
                    pass  # Keep the PR visible if the detail request fails.
            yield dict(kind="merged" if merged else "open", repo=identity(repo, ""),
                       title=mr["title"], ref=ref, url=url, branch=branch, targetBranch=target,
                       time=date.replace(tzinfo=None).isoformat(timespec="seconds"))
        if len(result) < 100:
            return
    raise ValueError()


def dedup(rows):
    unique = {}
    for row in rows:
        if row["kind"] == "dirty":
            key = ("file", row["path"], row["title"])
        elif row["kind"] == "ahead":
            key = ("commit", row["repo"], row["ref"])
        else:
            key = ("mr", row["repo"], row["ref"])
        if key not in unique or row["kind"] == "merged" or (row["kind"] == "ahead" and row["branch"]):
            unique[key] = row
    return sorted(unique.values(), key=lambda r: r["time"], reverse=True)


def main():
    os.umask(0o077)
    folder = HOME / "code-reports"
    folder.mkdir(parents=True, exist_ok=True)
    config = folder / "roots.json"
    roots = json.loads(config.read_text()) if config.exists() else [Path.home()/x for x in DEFAULTS]
    if not isinstance(roots, list) or not all(isinstance(r, (str, Path)) and str(r) for r in roots):
        raise ValueError("roots.json 需要目录数组")
    day = dt.datetime.now().replace(hour=0, minute=0, second=0, microsecond=0)
    warnings = [f"目录不可用 · {r}" for r in roots if config.exists() and not Path(r).expanduser().is_dir()]
    with concurrent.futures.ThreadPoolExecutor(4) as pool:
        jobs = {(host, merged): pool.submit(list, cloud(host, merged, day))
                for host in (HOST, "github.com") for merged in (False, True)}
        paths = discover(roots, warnings)
        groups = {}
        rows, repos, readable = local(paths, warnings, groups)
        daily = collect_daily(groups, day, warnings)
        for (host, merged), job in jobs.items():
            try:
                rows.extend(job.result())
            except (OSError, subprocess.SubprocessError, ValueError, KeyError, TypeError, AttributeError):
                warnings.append(host + (" 已合入" if merged else " 待合入") + "查询失败，请检查登录或网络")
    other = sorted({repo.split("/")[0] for repo in repos
                    if "/" in repo and repo.split("/")[0] not in ("", HOST, "github.com")})
    if other:
        warnings.append("仅统计本地 · " + "、".join(other))
    report = dict(date=str(day.date()), updated=dt.datetime.now().isoformat(timespec="seconds"),
                  repositories=len(repos), trees=readable, warnings=warnings, rows=dedup(rows), commits=daily)
    with tempfile.NamedTemporaryFile(dir=folder, mode="w", delete=False) as f:
        json.dump(report, f, ensure_ascii=False)
    os.replace(f.name, folder / (report["date"] + ".json"))


if __name__ == "__main__":
    main()
