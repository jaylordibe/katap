# Releasing Katap

For the repository's owner. A Katap release is an **annotated tag `vX.Y.Z`,
signed with an SSH key** listed in [`release-signers`](../release-signers), and a
GitHub Release for that tag.

## What a server checks

`install.sh` installs only a release it can verify:

- **The keys it trusts** are pinned on the server, in `/etc/katap/release-signers`, at its first install: a copy of `RELEASE_SIGNERS` in the `install.sh` it ran, which holds the same lines as the repository's `release-signers` (`tests/run.sh` checks they agree).
- **The tag** must be an annotated tag object that names itself `vX.Y.Z` (the tag asked for) and names the commit the tag points to, signed by one of those keys. A lightweight tag carries no signature, and is refused.
- **No downgrade:** a release older than the one installed is refused without `--allow-downgrade`.
- **Rotation:** once a release is verified, its own `release-signers` list replaces the server's pinned keys, but only when that release is newer than the one installed and the list has at least one key line (comments are ignored). So a release signed by a trusted key can name the keys after it, and a downgrade can never bring back a retired key.

Each refusal changes nothing; [Updating Katap](updating.md#what-the-installer-refuses) lists them.

## The first signing key

`RELEASE_SIGNERS` in `install.sh` and `release-signers` are empty until the owner
adds a key, and no release can be installed until then. Before tagging v3.0.0:

1. **Make a dedicated key**, with a passphrase, used for nothing else:
   ```bash
   ssh-keygen -t ed25519 -C "katap release signing" -f ~/.ssh/katap_release_ed25519
   ```
2. **Write its allowed-signers line**, `<name> namespaces="git" <key type> <key>`:
   ```bash
   printf '%s namespaces="git" %s\n' jay "$(cut -d' ' -f1-2 ~/.ssh/katap_release_ed25519.pub)"
   ```
3. **Add that line** to the end of `release-signers`, under its comments, and put
   the same line in `install.sh`, between the quotes of `RELEASE_SIGNERS=''`:
   ```bash
   RELEASE_SIGNERS='jay namespaces="git" ssh-ed25519 AAAA…'
   ```
4. **Run `tests/run.sh`**, then merge the change to `main` through a pull request.
   `install.sh` is served from `main`, so only once it is there do new servers, and
   servers upgrading from v2, pin the key.

## Release order

The first signed release goes out in one go: the commit that adds the first key
to `release-signers` and to `RELEASE_SIGNERS` in `install.sh`, its push to `main`,
the signed tag, and the GitHub Release. `install.sh` on `main` installs only signed
releases, and every v1 and v2 tag is unsigned, so from that push until a signed v3
release is the Latest, new installs from `main` refuse, and change nothing.

## Cutting a release

From a checkout of `main` at the commit to release:

1. **Sign the tag** with the release key, loaded in your SSH agent:
   ```bash
   ssh-add ~/.ssh/katap_release_ed25519
   git -c gpg.format=ssh -c user.signingkey="$HOME/.ssh/katap_release_ed25519.pub" \
       tag -s v3.0.0 -m "Katap v3.0.0"
   ```
2. **Check it** against the repository's signers, as a server will:
   ```bash
   git -c gpg.format=ssh -c gpg.ssh.allowedSignersFile=release-signers verify-tag v3.0.0
   ```
   It prints `Good "git" signature for jay with ED25519 key …`.
3. **Push the tag:** `git push origin v3.0.0`.
4. **Publish the GitHub Release** for that tag, never letting GitHub make the tag
   itself (it would be lightweight, and unsigned):
   ```bash
   gh release create v3.0.0 --verify-tag --title "Katap v3.0.0" --notes-file notes.md
   ```
   `--verify-tag` refuses when the tag is not on GitHub yet. A new major version's
   notes link its section of [Updating Katap](updating.md).
5. **Install it on a test server:**
   `curl -fsSL https://raw.githubusercontent.com/jaylordibe/katap/main/install.sh | sudo bash -s -- --version v3.0.0`.

Protect the repository so a tag or release cannot be moved after the fact: see
[The installer](security.md#the-installer).

## Rotating the key

A server trusts only the keys it has pinned, and adopts a release's
`release-signers` once that release verifies. So rotate across two releases:

1. Make the new key as in [The first signing key](#the-first-signing-key), and
   list **both** the old and the new line in `release-signers` and in
   `RELEASE_SIGNERS`. Release that, **signed with the old key**. Each server that
   installs it pins both.
2. Sign the releases after it with the new key.
3. Once every server has installed a release from step 1 on, drop the old line
   from both files in a further release.

A server that skips the release of step 1 refuses those signed by the new key
alone: install that release first, with `--version`. New servers pin whatever
`install.sh` on `main` holds, so keep its `RELEASE_SIGNERS` equal to
`release-signers` throughout.

**A lost or leaked key.** While another trusted key exists, release with it a
`release-signers` without the lost one; servers drop it when they install that
release. A leaked key can sign a release that names its holder's keys, so release
the replacement at once, and treat any release you did not make as hostile. When
no trusted key is left, re-pin each server by hand, after updating `install.sh` on
`main`: `sudo rm /etc/katap/release-signers`, then run the installer again, which
pins its `RELEASE_SIGNERS`.
