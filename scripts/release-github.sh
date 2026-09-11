#!/usr/bin/env python3
"""
Generic GitHub Release and APK Asset Upload Script for Android projects.
Supports single or multi-APK (flavor/ABI splits) projects.
Features:
  - Auto-detects project/app name, repository, and version
  - Verifies git state (uncommitted changes, sync with upstream remote)
  - Builds release APKs via Gradle
  - Discovers all generated release APKs (handles ABI splits & flavors)
  - Creates/updates annotated git tag
  - Publishes GitHub release with auto-generated release notes and attached APK asset(s)
"""
import sys
import os
import subprocess
import shutil
import re
import json
import argparse
from pathlib import Path
from datetime import datetime

# ==============================================================================
# Configuration Defaults
# ==============================================================================
# Easily configurable default build type ('debug' or 'release').
# Can be overridden by:
#   1. version.properties (e.g. defaultBuildType=debug or defaultBuildType=release)
#   2. Environment variable: RELEASE_BUILD_TYPE
#   3. CLI options: -b/--build-type <debug|release> or -t/--task <GradleTask>
DEFAULT_BUILD_TYPE = os.environ.get("RELEASE_BUILD_TYPE", "debug").lower()

def get_build_number(custom_build_number: str = None) -> str:
    if custom_build_number and custom_build_number.strip():
        return custom_build_number.strip()
    env_bn = os.environ.get("BUILD_NUMBER")
    if env_bn and env_bn.strip():
        return env_bn.strip()
    return datetime.now().strftime("%y%m%d%H%M%S")

def check_remote_tag_exists(project_root: Path, tag_name: str) -> bool:
    try:
        res = subprocess.run(
            ["git", "ls-remote", "--tags", "origin", f"refs/tags/{tag_name}"],
            cwd=str(project_root),
            capture_output=True,
            text=True
        )
        return bool(res.stdout.strip())
    except Exception:
        return False

def get_git_remote_repo(project_root: Path, remote_name: str = "origin") -> str:
    """Extract owner/repo from a git remote URL."""
    try:
        res = subprocess.run(
            ["git", "config", "--get", f"remote.{remote_name}.url"],
            cwd=str(project_root),
            capture_output=True,
            text=True
        )
        if res.returncode == 0 and res.stdout.strip():
            url = res.stdout.strip()
            match = re.search(r'github\.com[:/]([a-zA-Z0-9_.-]+/[a-zA-Z0-9_.-]+?)(?:\.git)?$', url)
            if match:
                return match.group(1)
    except Exception:
        pass
    return None

def get_gh_default_repo(project_root: Path) -> str:
    """Get the currently configured GitHub CLI default repository, if any."""
    try:
        res = subprocess.run(
            ["gh", "repo", "set-default", "--view"],
            cwd=str(project_root),
            capture_output=True,
            text=True
        )
        combined = (res.stdout + "\n" + res.stderr).strip()
        if res.returncode == 0 and "No default remote repository" not in combined:
            output = res.stdout.strip()
            if "/" in output and not output.startswith("X "):
                return output
    except Exception:
        pass
    return None

def ensure_gh_default_repo(project_root: Path, explicit_repo: str = None) -> str:
    """Ensure GitHub CLI knows which default remote repository to use."""
    if explicit_repo and explicit_repo.strip():
        return explicit_repo.strip()

    default_repo = get_gh_default_repo(project_root)
    if default_repo:
        return default_repo

    # Attempt to auto-configure from origin remote
    origin_repo = get_git_remote_repo(project_root, "origin")
    if origin_repo:
        set_res = subprocess.run(
            ["gh", "repo", "set-default", origin_repo],
            cwd=str(project_root),
            capture_output=True,
            text=True
        )
        if set_res.returncode == 0:
            print(f"ℹ️  Configured GitHub CLI default repository to '{origin_repo}'.")
            return origin_repo

    # If running interactively in a TTY, let user pick
    if sys.stdin.isatty():
        print("⚠️  No default remote repository set for GitHub CLI. Please select one:")
        try:
            interactive_res = subprocess.run(["gh", "repo", "set-default"], cwd=str(project_root))
            if interactive_res.returncode == 0:
                default_repo = get_gh_default_repo(project_root)
                if default_repo:
                    return default_repo
        except Exception:
            pass

    print("❌ Error: No default remote repository has been set for GitHub CLI.", file=sys.stderr)
    print("   Please run 'gh repo set-default' to select a default repository.", file=sys.stderr)
    sys.exit(1)

def get_app_name(project_root: Path, explicit_name: str = None, repo_slug: str = None) -> str:
    if explicit_name:
        return explicit_name
    for env_var in ("APP_NAME", "PROJECT_NAME"):
        val = os.environ.get(env_var)
        if val:
            return val.strip()

    # Try gh repo view
    try:
        cmd = ["gh", "repo", "view", "--json", "name", "-q", ".name"]
        if repo_slug:
            cmd.extend(["--repo", repo_slug])
        res = subprocess.run(
            cmd,
            cwd=str(project_root),
            capture_output=True,
            text=True
        )
        if res.returncode == 0 and res.stdout.strip():
            return res.stdout.strip()
    except Exception:
        pass

    # Try git remote url
    try:
        res = subprocess.run(
            ["git", "config", "--get", "remote.origin.url"],
            cwd=str(project_root),
            capture_output=True,
            text=True
        )
        if res.returncode == 0 and res.stdout.strip():
            url = res.stdout.strip()
            repo = url.rstrip("/").split("/")[-1]
            if repo.endswith(".git"):
                repo = repo[:-4]
            if repo:
                return repo
    except Exception:
        pass

    return project_root.name

def find_version_file(project_root: Path, explicit_file: str = None) -> Path:
    if explicit_file:
        p = Path(explicit_file)
        if not p.is_absolute():
            p = project_root / p
        if p.is_file():
            return p
        print(f"❌ Error: Specified version file not found: {p}", file=sys.stderr)
        sys.exit(1)

    env_path = os.environ.get("VERSION_FILE")
    if env_path:
        p = Path(env_path)
        if not p.is_absolute():
            p = project_root / p
        if p.is_file():
            return p

    candidates = [
        project_root / "version.properties",
        project_root / "app" / "build.gradle.kts",
        project_root / "app" / "build.gradle",
        project_root / "build.gradle.kts",
        project_root / "build.gradle",
    ]
    for c in candidates:
        if c.is_file():
            return c

    for p in project_root.glob("*/version.properties"):
        if p.is_file():
            return p

    return None

def parse_version_info(target_file: Path):
    content = target_file.read_text(encoding="utf-8")
    name_match = re.search(r'(?m)^[ \t]*(?:baseVersionName|versionName|appVersionName|VERSION_NAME)[ \t]*[:=]?[ \t]*["\']?([^"\'\s\r\n]+)["\']?', content)
    code_match = re.search(r'(?m)^[ \t]*(?:appVersionCode|versionCode|VERSION_CODE)[ \t]*[:=]?[ \t]*(\d+)', content)
    type_match = re.search(r'(?m)^[ \t]*(?:defaultBuildType|buildType|BUILD_TYPE)[ \t]*[:=]?[ \t]*["\']?([^"\'\s\r\n]+)["\']?', content)

    if not name_match or not code_match:
        return None, None, None
    build_type = type_match.group(1).strip().lower() if type_match else None
    return name_match.group(1), int(code_match.group(1)), build_type

def find_apks(project_root: Path, explicit_apk: str = None, flavor: str = None, build_type: str = "debug") -> list:
    if explicit_apk:
        p = Path(explicit_apk)
        if not p.is_absolute():
            p = project_root / p
        if p.is_file():
            return [p]
        print(f"❌ Error: Specified APK not found: {p}", file=sys.stderr)
        sys.exit(1)

    # Search for built APKs across standard and flavored output paths
    candidates = []
    # 1. Recursive glob in build/outputs/apk
    for p in project_root.glob("**/build/outputs/apk/**/*.apk"):
        # Must match the requested build type (e.g. debug or release)
        if build_type.lower() not in p.parts and build_type.lower() not in p.name.lower():
            continue
        if "androidTest" in p.name or "unaligned" in p.name:
            continue
        # Ignore previously renamed/copied versioned release artifacts (e.g. *-v20.2.6.apk),
        # but do not filter out valid ABI names like armeabi-v7a or arm64-v8a.
        if re.search(r'-v(?!7a\b|8a\b)', p.name):
            continue
        if flavor and flavor.lower() not in str(p).lower():
            continue
        candidates.append(p)

    # De-duplicate by canonical path
    unique = []
    seen = set()
    for p in candidates:
        if p.resolve() not in seen:
            seen.add(p.resolve())
            unique.append(p)

    # Prefer newer files
    unique.sort(key=lambda x: x.stat().st_mtime, reverse=True)
    return unique

def detect_tag_name(project_root: Path, version_name: str, explicit_tag: str = None, prefix: str = None) -> str:
    if explicit_tag:
        return explicit_tag
    if prefix is not None:
        return f"{prefix}{version_name}"

    # Auto-detect existing tag style from git repo
    try:
        res = subprocess.run(["git", "tag", "-l"], cwd=str(project_root), capture_output=True, text=True)
        tags = [t.strip() for t in res.stdout.splitlines() if t.strip()]
        if tags:
            v_count = sum(1 for t in tags if t.startswith("v"))
            no_v_count = sum(1 for t in tags if re.match(r'^\d+\.', t))
            if no_v_count > v_count:
                return version_name
    except Exception:
        pass

    return f"v{version_name}"

def get_latest_release(project_root: Path, repo_slug: str = None):
    """Query GitHub CLI for the latest repository release."""
    try:
        cmd = ["gh", "release", "list", "--json", "tagName,name,publishedAt,isLatest,isDraft,isPrerelease", "--limit", "5"]
        if repo_slug:
            cmd.extend(["--repo", repo_slug])
        res = subprocess.run(
            cmd,
            cwd=str(project_root),
            capture_output=True,
            text=True
        )
        if res.returncode == 0 and res.stdout.strip():
            releases = json.loads(res.stdout)
            if releases:
                latest = next((r for r in releases if r.get("isLatest")), releases[0])
                tag = latest.get("tagName", "")
                name = latest.get("name", "")
                pub_date = (latest.get("publishedAt") or "")[:10]

                label = tag
                if name and name != tag:
                    label += f" - {name}"
                if pub_date:
                    label += f" ({pub_date})"
                return label, tag
    except Exception:
        pass
    return None, None

def main():
    parser = argparse.ArgumentParser(
        description="Generic GitHub Release and APK Asset Upload Script.",
        formatter_class=argparse.RawDescriptionHelpFormatter,
        epilog="Examples:\n"
               "  ./scripts/release-github.sh\n"
               "  ./scripts/release-github.sh --yes\n"
               "  ./scripts/release-github.sh --draft\n"
               "  ./scripts/release-github.sh --flavor nonRoot_game\n"
               "  ./scripts/release-github.sh --task assembleNonRoot_gameDebug\n"
    )
    parser.add_argument("-n", "--name", dest="app_name", default=None, help="Application or release name (defaults to repository/project name)")
    parser.add_argument("-r", "--repo", dest="repo", default=None, help="GitHub repository (OWNER/REPO format, defaults to auto-detected default)")
    parser.add_argument("-f", "--file", dest="version_file", default=None, help="Path to version file (defaults to version.properties or build.gradle[.kts])")
    parser.add_argument("-b", "--build-type", dest="build_type", choices=["debug", "release"], default=None, help=f"Build type to assemble: 'debug' or 'release' (default: {DEFAULT_BUILD_TYPE})")
    parser.add_argument("-t", "--task", dest="gradle_task", default=None, help="Explicit Gradle task to assemble APKs (e.g., assembleDebug, assembleRelease)")
    parser.add_argument("--flavor", dest="flavor", default=None, help="Filter APKs by product flavor (e.g., nonRoot_game)")
    parser.add_argument("--apk", dest="apk_path", default=None, help="Explicit path to built APK file to upload")
    parser.add_argument("--tag", dest="explicit_tag", default=None, help="Explicit git release tag (e.g., v20.2.7 or 20.2.7)")
    parser.add_argument("--tag-prefix", dest="tag_prefix", default=None, help="Prefix for version tag (e.g. 'v' or '')")
    parser.add_argument("--include-build-number", dest="include_build_number", action="store_true", default=None, help="Include build number in the release tag")
    parser.add_argument("--no-build-number", dest="include_build_number", action="store_false", help="Do not include build number in the release tag")
    parser.add_argument("--build-number", dest="custom_build_number", default=None, help="Explicit build number to use (defaults to timestamp yyMMddHHmmss)")
    parser.add_argument("--force-tag", action="store_true", help="Force overwrite/push git tag if it already exists")
    parser.add_argument("--title", dest="release_title", default=None, help="Custom release title (defaults to release tag)")
    parser.add_argument("--notes", dest="custom_notes", default=None, help="Custom release notes to include above auto-generated changelog")
    parser.add_argument("-y", "--yes", action="store_true", help="Skip confirmation prompt")
    parser.add_argument("--draft", action="store_true", help="Save release as draft on GitHub")
    parser.add_argument("--prerelease", action="store_true", help="Mark release as pre-release on GitHub")

    args = parser.parse_args()

    script_dir = Path(__file__).resolve().parent
    project_root = script_dir.parent

    # 1. Check gh CLI
    if not shutil.which("gh"):
        print("❌ Error: GitHub CLI ('gh') is not installed or not in PATH.", file=sys.stderr)
        print("   Install it via Homebrew (brew install gh) or package manager.", file=sys.stderr)
        sys.exit(1)

    # 2. Check gh auth
    auth_check = subprocess.run(["gh", "auth", "status"], cwd=str(project_root), capture_output=True, text=True)
    if auth_check.returncode != 0:
        print("❌ Error: You are not authenticated with GitHub CLI ('gh').", file=sys.stderr)
        print("   Please run: gh auth login", file=sys.stderr)
        sys.exit(1)

    # 3. Ensure GitHub CLI default repository is resolved
    repo_slug = ensure_gh_default_repo(project_root, args.repo)

    # 4. Resolve app name and version
    app_name = get_app_name(project_root, args.app_name, repo_slug)
    version_file = find_version_file(project_root, args.version_file)
    if not version_file:
        print(f"❌ Error: Could not locate version.properties or build.gradle[.kts] in {project_root}", file=sys.stderr)
        sys.exit(1)

    version_name, version_code, file_build_type = parse_version_info(version_file)
    if not version_name or version_code is None:
        print(f"❌ Error: Could not parse versionCode or versionName from {version_file}", file=sys.stderr)
        sys.exit(1)

    # Determine default build type (script constant, version.properties, or env var)
    configured_default = file_build_type if file_build_type in ("debug", "release") else DEFAULT_BUILD_TYPE
    if configured_default not in ("debug", "release"):
        configured_default = "debug"

    # Resolve active build type and Gradle task
    build_type = args.build_type
    gradle_task = args.gradle_task

    if not build_type and not gradle_task:
        if not args.yes:
            default_prompt = "[Debug/release]" if configured_default == "debug" else "[debug/Release]"
            try:
                choice = input(f"Assemble debug or release build? {default_prompt} (default: {configured_default}): ").strip().lower()
                if not choice:
                    build_type = configured_default
                elif choice in ("d", "debug"):
                    build_type = "debug"
                elif choice in ("r", "release"):
                    build_type = "release"
                else:
                    print(f"⚠️  Unrecognized input '{choice}'. Using default '{configured_default}'.")
                    build_type = configured_default
            except (KeyboardInterrupt, EOFError):
                print("\nAborted.")
                sys.exit(130)
        else:
            build_type = configured_default
    elif gradle_task and not build_type:
        build_type = "release" if "release" in gradle_task.lower() else "debug"

    if not gradle_task:
        flavor_part = args.flavor if args.flavor else ""
        gradle_task = f"assemble{flavor_part}{build_type.capitalize()}"

    build_number = get_build_number(args.custom_build_number)

    # 5. Fetch latest GitHub release
    latest_release_label, latest_tag = get_latest_release(project_root, repo_slug)

    # Determine release tag
    include_build_number = args.include_build_number
    if args.explicit_tag:
        tag = args.explicit_tag
        tag_without_build = tag
        tag_with_build = tag
        include_build_number = False
    else:
        tag_without_build = detect_tag_name(project_root, version_name, prefix=args.tag_prefix)
        tag_with_build = detect_tag_name(project_root, f"{version_name}.{build_number}", prefix=args.tag_prefix)

    print("=========================================")
    print(f"🚀 {app_name} GitHub Release & APK Upload")
    print("=========================================")
    print(f"Repository     : {repo_slug}")
    if latest_release_label:
        print(f"Latest Release : {latest_release_label}")
    else:
        print("Latest Release : None (first release)")
    print(f"Target Version : {version_name} (versionCode: {version_code})")
    print(f"Build Number   : {build_number}")
    print(f"Version Source : {version_file.relative_to(project_root)}")
    print(f"Build Type     : {build_type}")
    print(f"Gradle Task    : {gradle_task}")
    if args.flavor:
        print(f"Target Flavor  : {args.flavor}")
    print("=========================================")

    # Prompt whether to include build number if not explicitly specified via CLI flags
    if not args.explicit_tag:
        if include_build_number is None:
            if not args.yes:
                tag_collides = (latest_tag == tag_without_build) or check_remote_tag_exists(project_root, tag_without_build)
                if tag_collides:
                    print(f"⚠️  Notice: Base tag '{tag_without_build}' matches latest release or already exists on remote origin.")
                    prompt_str = f"Include build number in tag that gets created? (e.g., '{tag_with_build}') [Y/n]: "
                    default_choice = True
                else:
                    prompt_str = f"Include build number in tag that gets created? (e.g., '{tag_with_build}') [y/N]: "
                    default_choice = False

                try:
                    ans = input(prompt_str).strip().lower()
                    if not ans:
                        include_build_number = default_choice
                    else:
                        include_build_number = ans in ("y", "yes")
                except (KeyboardInterrupt, EOFError):
                    print("\nAborted.")
                    sys.exit(130)
            else:
                include_build_number = False

        tag = tag_with_build if include_build_number else tag_without_build
        print(f"🏷️  Release Tag: {tag}\n")
    else:
        print(f"🏷️  Release Tag: {tag}\n")

    if latest_tag == tag:
        print(f"⚠️  Warning: Tag '{tag}' matches the latest release tag on GitHub!")
        print("   Consider running './scripts/bump-version.sh' first if you haven't bumped yet.\n")

    # Confirmation
    if not args.yes:
        try:
            confirm = input(f"Proceed to build APK(s) and create release '{tag}'? [Y/n]: ").strip().lower()
            if confirm and confirm not in ("y", "yes"):
                print("Aborted.")
                sys.exit(0)
        except (KeyboardInterrupt, EOFError):
            print("\nAborted.")
            sys.exit(130)

    # 5. Git Status and Synchronization Validation
    status_proc = subprocess.run(["git", "status", "--porcelain"], cwd=str(project_root), capture_output=True, text=True)
    if status_proc.stdout.strip():
        print("❌ Error: Working tree has uncommitted changes. Please commit or stash them first:", file=sys.stderr)
        for line in status_proc.stdout.strip().splitlines():
            print(f"   {line}", file=sys.stderr)
        sys.exit(1)

    branch_proc = subprocess.run(["git", "rev-parse", "--abbrev-ref", "HEAD"], cwd=str(project_root), capture_output=True, text=True)
    current_branch = branch_proc.stdout.strip()

    upstream_proc = subprocess.run(["git", "rev-parse", "--abbrev-ref", "--symbolic-full-name", "@{u}"], cwd=str(project_root), capture_output=True, text=True)
    if upstream_proc.returncode == 0:
        upstream = upstream_proc.stdout.strip()
        ahead_proc = subprocess.run(["git", "rev-list", f"{upstream}..HEAD", "--count"], cwd=str(project_root), capture_output=True, text=True)
        ahead_count = int(ahead_proc.stdout.strip() or 0)
        if ahead_count > 0:
            print(f"⚠️  Notice: You have {ahead_count} unpushed commit(s) on branch '{current_branch}'.")
            if not args.yes:
                try:
                    push_confirm = input(f"Push {current_branch} to {upstream} now? [Y/n]: ").strip().lower()
                except (KeyboardInterrupt, EOFError):
                    print("\nAborted.")
                    sys.exit(130)
                if push_confirm and push_confirm not in ("y", "yes"):
                    print("❌ Aborted: Commits must be pushed to GitHub before releasing.", file=sys.stderr)
                    sys.exit(1)
            print(f"🚀 Pushing {current_branch} to {upstream}...")
            push_res = subprocess.run(["git", "push"], cwd=str(project_root))
            if push_res.returncode != 0:
                print("❌ Failed to push commits.", file=sys.stderr)
                sys.exit(push_res.returncode)
    else:
        print(f"⚠️  Warning: Current branch '{current_branch}' has no upstream remote configured.", file=sys.stderr)

    # 6. Build APK(s)
    print(f"\n📦 Building {build_type} APK(s) with Gradle ({gradle_task})...")
    gradlew = project_root / "gradlew"
    if not gradlew.exists():
        print(f"❌ Error: Gradle wrapper not found at {gradlew}", file=sys.stderr)
        sys.exit(1)

    # Ensure Gradle uses the resolved build number
    os.environ["BUILD_NUMBER"] = build_number

    # Execute via mise if available, else directly
    build_cmd = [str(gradlew), gradle_task, f"-PbuildNumber={build_number}"]
    if shutil.which("mise"):
        build_cmd = ["mise", "exec", "--"] + build_cmd

    build_res = subprocess.run(build_cmd, cwd=str(project_root))
    if build_res.returncode != 0:
        print("❌ Gradle build failed.", file=sys.stderr)
        sys.exit(build_res.returncode)

    # Determine flavor filter from task if not explicitly given
    flavor = args.flavor
    if not flavor and "assemble" in gradle_task:
        task_flavor = re.sub(r'^assemble', '', gradle_task, flags=re.IGNORECASE)
        task_flavor = re.sub(r'(Release|Debug)$', '', task_flavor, flags=re.IGNORECASE)
        if task_flavor:
            flavor = task_flavor

    built_apks = find_apks(project_root, args.apk_path, flavor, build_type)
    if not built_apks:
        print(f"❌ Error: Could not find generated {build_type} APK(s).", file=sys.stderr)
        sys.exit(1)

    # Prepare named release assets
    prepared_apks = []
    latest_built_version = version_name
    print(f"\n📦 Found {len(built_apks)} {build_type} APK asset(s):")
    for apk_source in built_apks:
        orig_name = apk_source.stem
        # Warn if uploading an unsigned APK
        if "unsigned" in orig_name.lower():
            print(f"   ⚠️  Warning: {apk_source.name} is unsigned and cannot be installed directly on Android devices.", file=sys.stderr)
        # Clean up -unsigned suffix for naming if present
        clean_name = re.sub(r'(-unsigned|-aligned)$', '', orig_name)

        if len(built_apks) == 1 and not any(abi in clean_name for abi in ["arm64", "armeabi", "x86"]):
            target_filename = f"{app_name}-v{version_name}.apk"
        else:
            # Preserve flavor/ABI descriptor from filename, but append version
            target_filename = f"{clean_name}-v{version_name}.apk"

        # Read built version name from output-metadata.json if available
        built_version = version_name
        metadata_file = apk_source.parent / "output-metadata.json"
        if metadata_file.exists():
            try:
                meta = json.loads(metadata_file.read_text(encoding="utf-8"))
                elements = meta.get("elements", [])
                for elem in elements:
                    if elem.get("outputFile") == apk_source.name and "versionName" in elem:
                        built_version = elem["versionName"]
                        latest_built_version = built_version
                        break
                else:
                    if elements and "versionName" in elements[0]:
                        built_version = elements[0]["versionName"]
                        latest_built_version = built_version
            except Exception:
                pass

        apk_dest = apk_source.parent / target_filename
        shutil.copyfile(apk_source, apk_dest)
        prepared_apks.append(apk_dest)
        print(f"   • {apk_dest.name} (version: {built_version}, {apk_dest.stat().st_size / (1024*1024):.2f} MB)")

    # 7. Create Git Tag and Push Tag
    head_sha = subprocess.run(["git", "rev-parse", "HEAD"], cwd=str(project_root), capture_output=True, text=True).stdout.strip()
    tag_proc = subprocess.run(["git", "rev-parse", "-q", "--verify", f"refs/tags/{tag}"], cwd=str(project_root), capture_output=True, text=True)

    if tag_proc.returncode != 0:
        print(f"\n🏷️  Creating annotated git tag '{tag}' at commit {head_sha[:7]}...")
        tag_create = subprocess.run(["git", "tag", "-a", tag, "-m", f"Release {tag}"], cwd=str(project_root))
        if tag_create.returncode != 0:
            print("❌ Failed to create git tag.", file=sys.stderr)
            sys.exit(tag_create.returncode)
    else:
        tagged_commit = subprocess.run(["git", "rev-list", "-n", "1", tag], cwd=str(project_root), capture_output=True, text=True).stdout.strip()
        if tagged_commit != head_sha:
            print(f"\n🏷️  Updating existing git tag '{tag}' to HEAD ({head_sha[:7]})...")
            subprocess.run(["git", "tag", "-f", "-a", tag, "-m", f"Release {tag}"], cwd=str(project_root), check=True)

    print(f"⬆️  Pushing tag '{tag}' to origin...")
    push_cmd = ["git", "push", "origin", tag]
    if args.force_tag:
        push_cmd.append("--force")
    push_tag = subprocess.run(push_cmd, cwd=str(project_root))
    if push_tag.returncode != 0:
        print(f"❌ Failed to push tag '{tag}' to origin.", file=sys.stderr)
        if check_remote_tag_exists(project_root, tag):
            print("   Hint: Tag already exists on remote origin. Consider including the build number in the tag, bumping the version, or using --force-tag.", file=sys.stderr)
        sys.exit(push_tag.returncode)

    # 8. Create GitHub Release
    print(f"\n🌐 Creating GitHub release '{tag}' and uploading assets...")

    notes_parts = ["### 📦 Build Info"]
    notes_parts.append(f"- **Version:** `{version_name}`")
    if latest_built_version and latest_built_version != version_name:
        notes_parts.append(f"- **Build Number:** `{latest_built_version}`")
    notes_parts.append(f"- **Build Type:** `{build_type}`")
    notes_parts.append(f"- **Version Code:** `{version_code}`")
    notes_parts.append(f"- **Commit:** `{head_sha[:7]}`\n")

    if args.custom_notes:
        notes_parts.append(args.custom_notes.strip() + "\n")

    release_notes = "\n".join(notes_parts)
    default_title = args.release_title or (f"v{version_name}" if (tag.startswith("v") and not include_build_number) else tag)

    release_cmd = [
        "gh", "release", "create", tag,
        *[str(apk) for apk in prepared_apks],
        "--repo", repo_slug,
        "--title", default_title,
        "--notes", release_notes,
        "--generate-notes",
        "--target", head_sha
    ]

    if args.draft:
        release_cmd.append("--draft")
    if args.prerelease:
        release_cmd.append("--prerelease")

    res = subprocess.run(release_cmd, cwd=str(project_root))
    if res.returncode == 0:
        print(f"\n🎉 Successfully published release {tag} on GitHub!")
    else:
        print(f"\n❌ Failed to create GitHub release (exit code {res.returncode}).", file=sys.stderr)
        sys.exit(res.returncode)

if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        print("\nAborted.")
        sys.exit(130)
