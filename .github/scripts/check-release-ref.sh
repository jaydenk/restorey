#!/usr/bin/env bash
# check-release-ref.sh <event name> <ref> <ref name> <commit>
# The release workflow's first check (release.yml, "Check the tag or branch"), before any tool is installed or any
# secret used: a push run must be for a tag vX.Y.Z on a commit on main's history, and a manual run (a dry run) must be
# from main. It guards against a mistaken tag; a tag on a commit whose copy of release.yml was changed would skip it,
# which only someone who can push tags can do.
#
# The workflow passes GITHUB_EVENT_NAME, GITHUB_REF, GITHUB_REF_NAME and the checked-out commit as arguments, never
# written into a script. It runs in the checkout, whose "origin" it fetches main from. For a tag it prints one line on
# standard output, TAG_VERSION=<x.y.z>, which the workflow adds to $GITHUB_ENV (release.sh refuses the run unless it
# equals MARKETING_VERSION); for a dry run, nothing. Every message, ::error:: included, goes to standard error, where
# GitHub reads workflow commands as it does on standard output. scripts/test-release.sh runs it against a throwaway
# repository.
set -euo pipefail

[[ $# -eq 4 ]] || { echo "usage: check-release-ref.sh <event name> <ref> <ref name> <commit>" >&2; exit 2; }
event="$1" ref="$2" ref_name="$3" commit="$4"

fail() { echo "::error::$*" >&2; exit 1; }

case "$event" in
  push)
    [[ "$ref" == refs/tags/* ]] || fail "a push run must be for a tag, not $ref"
    tag="$ref_name"
    [[ "$tag" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] \
      || fail "the tag '$tag' isn't of the form vX.Y.Z (three numbers, for example v0.1.0)"
    # Fetched explicitly: a tag-triggered checkout needn't have brought main's ref along.
    git fetch --no-tags origin +refs/heads/main:refs/remotes/origin/main >&2
    git merge-base --is-ancestor "$commit" origin/main \
      || fail "the tag '$tag' is on commit $commit, which isn't on main; tag a commit on main"
    echo "TAG_VERSION=${tag#v}"
    echo "Release ${tag#v} from $commit, on main" >&2
    ;;
  workflow_dispatch)
    [[ "$ref" == refs/heads/main ]] \
      || fail "a dry run must be started from main, not $ref"
    echo "Dry run from main at $commit: no release is created and no DMG is kept" >&2
    ;;
  *)
    fail "unexpected event $event"
    ;;
esac
