"""Plan beta release identities and verify the archive before uploading it."""
import argparse
import os
import plistlib
import re
from pathlib import Path


def version(value):
    if not re.fullmatch(r"(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)", value):
        raise ValueError("app_version must be three canonical numeric components")
    return value


def build(value):
    if not re.fullmatch(r"[1-9][0-9]{0,3}(?:\.(?:0|[1-9][0-9]?)){0,2}", value):
        raise ValueError("build_number must have one to three numeric components (4/2/2 digits)")
    return value


def plan(env, project):
    existing_build = env.get("INPUT_BUILD_NUMBER", "")
    existing_version = env.get("INPUT_APP_VERSION", "")
    if existing_build or existing_version:
        if not existing_build or not existing_version:
            raise ValueError("distribution-only requires both build_number and app_version")
        return {"mode": "distribute", "app_version": version(existing_version),
                "build_number": build(existing_build)}
    run = env.get("GITHUB_RUN_NUMBER", "")
    attempt = env.get("GITHUB_RUN_ATTEMPT", "")
    if not re.fullmatch(r"[1-9][0-9]{0,3}", run):
        raise ValueError("GITHUB_RUN_NUMBER must be 1..9999; bump the version epoch before resetting the workflow")
    if not re.fullmatch(r"[1-9][0-9]?", attempt):
        raise ValueError("GITHUB_RUN_ATTEMPT must be 1..99")
    bases = re.findall(r'^\s+MARKETING_VERSION: "([0-9.]+)"\s*$', project.read_text(), re.M)
    if len(bases) != 1:
        raise ValueError("project.yml must declare exactly one quoted MARKETING_VERSION")
    epoch = version(bases[0]).split(".")[0]
    return {"mode": "upload", "app_version": f"{epoch}.{run}.{attempt}",
            "build_number": f"{run}.{attempt}"}


def verify(archive, app_version, build_number):
    version(app_version)
    build(build_number)
    with (archive / "Info.plist").open("rb") as handle:
        properties = plistlib.load(handle)["ApplicationProperties"]
    app_path = Path(properties["ApplicationPath"])
    if app_path.is_absolute() or ".." in app_path.parts:
        raise ValueError("invalid archived ApplicationPath")
    with (archive / "Products" / app_path / "Info.plist").open("rb") as handle:
        app = plistlib.load(handle)
    for label, values in (("archive", properties), ("app", app)):
        if (values.get("CFBundleShortVersionString"), values.get("CFBundleVersion")) != (app_version, build_number):
            raise ValueError(f"{label} version/build does not match the planned release")
    if app.get("CFBundleIdentifier") != "com.jonathanecole.msgr":
        raise ValueError("archive contains the wrong application")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="command", required=True)
    prepare = sub.add_parser("plan")
    prepare.add_argument("--project", type=Path, default=Path("project.yml"))
    check = sub.add_parser("verify")
    check.add_argument("archive", type=Path)
    check.add_argument("--app-version", required=True)
    check.add_argument("--build-number", required=True)
    args = parser.parse_args()
    try:
        if args.command == "plan":
            values = plan(os.environ, args.project)
            output = "".join(f"{key}={value}\n" for key, value in values.items())
            with Path(os.environ["GITHUB_OUTPUT"]).open("a") as handle:
                handle.write(output)
            print(output, end="")
        else:
            verify(args.archive, args.app_version, args.build_number)
            print(f"Verified archive: {args.app_version} ({args.build_number})")
    except (OSError, ValueError, KeyError, TypeError) as error:
        parser.exit(1, f"Release version error: {error}\n")


if __name__ == "__main__":
    main()
