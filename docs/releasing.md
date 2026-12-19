# Releasing Katap

For the repository's owner. A Katap release is a tag `vX.Y.Z` on `main` and a
GitHub Release for that tag. The installer takes the latest GitHub Release, or the
one `--version` names, and installs that tag's commit.

## What protects a release

The repository, not a key on each server:

- a ruleset that requires pull requests on `main`;
- a ruleset that blocks updating and deleting `v*` tags, so a tag always names the
  commit it was cut from;
- immutable releases, so a published release cannot be changed.

## Cutting a release

From a checkout of `main` at the commit to release:

1. **Tag it** and push the tag:
   ```bash
   git tag -a v3.0.0 -m "Katap v3.0.0"
   git push origin refs/tags/v3.0.0
   ```
2. **Publish the GitHub Release** for that tag:
   ```bash
   gh release create v3.0.0 --verify-tag --title "Katap v3.0.0" --notes-file notes.md
   ```
   `--verify-tag` refuses when the tag is not on GitHub yet, so the release never
   creates a tag of its own. A new major version's notes link its section of
   [Updating Katap](updating.md).
