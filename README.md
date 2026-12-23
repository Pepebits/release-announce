<p align="center"><img src="docs/banner.png" alt="release-announce" width="720"></p>

A reusable GitHub Actions workflow that announces a release on Telegram as a
[rich message](https://core.telegram.org/bots/api#rich-messages). Call it from
your release workflow, tell it where the notes come from and what to install,
and it posts one tidy message per release.

## The message

Top to bottom:

1. The banner image: `banner_url` if set, otherwise the repository's own
   banner when it has one at the tag.
2. A title, "🚀 *project* **1.2.3**", and under it either the tag's subject
   line in italics ("✨ …") or, for changelog notes, the release date.
3. The notes. Each section ("Fixes" over a list, or `### Fixed` in a
   changelog) is folded into a collapsed section with an emoji (✨ added or
   features, 🔄 changed, ⚠️ deprecated, upgrade or breaking notes, 🗑️ removed,
   🐛 fixed, 🔒 security, 📦 dependencies, 📝 anything else; a title that starts
   with an emoji keeps its own), so a long list
   does not bury the rest; `fold` can leave short ones open. An "Upgrade
   note:" or "Breaking note:" paragraph is folded the same way under a ⚠️
   title; what follows its blank line stays in sight. Wrapped lines are joined
   back together. Notes too long for one message are cut, at a whole item
   where one ends close enough to the limit, otherwise at a line or a word,
   and end with a link to the full notes.
4. A divider, the install command in a code block (Telegram gives it a copy
   button), buttons, and an optional footer line.

Notes are sent as structured blocks, never as Markdown or HTML, so nothing in
a changelog can break the message. The inline Markdown changelogs use is read
into real formatting: `code` spans, `[text](https://…)`, `[text][name]` and
`<https://…>` links, bare `https://` URLs, `**bold**` or `__bold__`, `*italic*`
or `_italic_`, and `~~strikethrough~~`, nested as written. A relative link such
as `[guide](docs/guide.md)` points at the file on GitHub, at the tag, and an
image becomes a link to it. A `\*` escape, and any other
punctuation such as `2 * 3` or `snake_case`, stays literal. Lists may use `-`,
`*` or `+`, or be numbered (`1.`), and an indented item nests under the one
above, up to five levels deep.

A section keeps its structure: prose before or instead of a list, several
paragraphs and ```` ``` ```` fenced code inside an item, `####` sub-headings,
`>` quotes, Markdown tables, `---` rules and `- [x]` task checkboxes all come
through as the matching Telegram blocks. Inside a fenced code block nothing is
read as Markdown, a `## ` or `### ` line included, and the code is kept exactly
as written, tabs and all. Link definitions (`[1.0.0]: https://…`) and
`<!-- comments -->` are left out.

The message needs Bot API 10.3 or later, which api.telegram.org runs.

## Using it

Run it after the release is installable, and `needs:` whatever publishes it.
`@v1` follows the latest 1.x release; what each one changed is in the
[changelog](CHANGELOG.md), and a full tag such as `@v1.4.0` pins one.

### A Docker image, notes from the annotated tag

```yaml
# .github/workflows/publish.yml, after the job that pushes the image
  announce:
    needs: publish
    if: startsWith(github.ref, 'refs/tags/v')
    permissions:
      contents: read
    uses: Pepebits/release-announce/.github/workflows/announce.yml@v1
    with:
      tag: ${{ github.ref_name }}
      notes_source: tag
      install_title: 🐳 Docker image
      install_command: docker pull ghcr.io/pepebits/share-stories:{version}
      buttons: >-
        [{"text": "📝 Notes", "url": "{repo_url}/releases/tag/{tag}"},
         {"text": "📦 Package", "url": "{repo_url}/pkgs/container/share-stories"}]
      footer: 🏷️ Also tagged {minor} and latest
    secrets: inherit
```

The tag has to be annotated for there to be notes: `git tag -a v1.2.3`, with a
subject line, a blank line, then paragraphs and `- ` lists. A lightweight tag
is announced without notes.

Tags without the `v` (`1.2.3`) work too; `{version}` is the same either way.
The `if:` above only matches `v` tags, so a repository tagging `1.2.3` checks
for `refs/tags/` instead, or triggers the workflow on its own tag pattern.

### An npm package, notes from CHANGELOG.md

A tag does not mean an npm version is installable when publishing waits for a
human to approve it, so run the announcement by hand afterwards (or in a job
that checks `npm view`):

```yaml
# .github/workflows/announce.yml
on:
  workflow_dispatch:
    inputs:
      tag:
        description: Existing release tag, e.g. v1.2.3
        required: true
      chat:
        type: choice
        options: [test, announcements]
        default: test
      dry_run:
        type: boolean
        default: true

jobs:
  announce:
    permissions:
      contents: read
    uses: Pepebits/release-announce/.github/workflows/announce.yml@v1
    with:
      tag: ${{ inputs.tag }}
      chat: ${{ inputs.chat }}
      dry_run: ${{ inputs.dry_run }}
      notes_source: changelog
      project_name: my-package
      install_title: 📦 npm
      install_command: npm i @scope/my-package@{version}
      buttons: >-
        [{"text": "📝 Changelog", "url": "{repo_url}/blob/{tag}/CHANGELOG.md"},
         {"text": "📦 npm", "url": "https://www.npmjs.com/package/@scope/my-package/v/{version}"}]
    secrets: inherit
```

The changelog is read at the tag. The workflow takes the section headed
`## [1.2.3]` (optionally followed by ` — date` or ` - date`) up to the next
`## `, in [Keep a Changelog](https://keepachangelog.com/) form. If there is
none it warns and announces without notes.

### A monorepo, one announcement per package

A repository that releases several packages tags each with its own prefix,
say `my-lib-v1.2.3` for the npm package and `my-lib-php-v1.2.3` for the PHP
one, and keeps a changelog per package. Call the workflow once per package,
with `tag_prefix` saying what comes before the version:

```yaml
# .github/workflows/publish.yml, triggered by both tag patterns
  announce-php:
    needs: php
    if: startsWith(github.ref_name, 'my-lib-php-v')
    permissions:
      contents: read
    uses: Pepebits/release-announce/.github/workflows/announce.yml@v1
    with:
      tag: ${{ github.ref_name }}
      tag_prefix: my-lib-php-
      project_name: my-lib-php
      notes_source: changelog
      changelog_path: packages/php/CHANGELOG.md
      install_title: 🐘 Composer
      install_command: composer require acme/my-lib:^{version}
      buttons: >-
        [{"text": "📝 Changelog", "url": "{repo_url}/blob/{tag}/packages/php/CHANGELOG.md"},
         {"text": "📦 Packagist", "url": "https://packagist.org/packages/acme/my-lib#v{version}"}]
    secrets: inherit
```

`{version}` and `{minor}` come from what follows the prefix (`1.2.3`, with or
without its `v`), while `{tag}` stays the whole tag, so release and changelog
links still point at the right one. A tag that does not start with the prefix
is rejected, so a PHP tag can never be announced as the npm package. The
npm side is the same with `tag_prefix: my-lib-` and its own changelog, but it
is run by hand if its publishing waits for an approval, as in the previous
example. Each package can also have its own `banner_path` or `banner_url`.

Without `tag_prefix` nothing changes: the tag must be `vX.Y.Z` or `X.Y.Z`.

### An external banner

For repositories without a banner of their own, point `banner_url` at an
image service, such as a generated social card:

```yaml
    with:
      tag: ${{ github.ref_name }}
      banner_url: https://opensoutheners.com/gh_card/{repo}
```

`{repo}` becomes the repository's name (`laravel-apiable` in
`open-southeners/laravel-apiable`), so the same value fits every repository.
To set it once, keep it as an organization (or repository) variable and pass
it on; an empty or missing variable falls back to `banner_path`:

```yaml
      banner_url: ${{ vars.ANNOUNCE_BANNER_URL }}
```

Telegram downloads the image itself when the message is sent, so the URL must
be public and answer with an image (`image/png`, `image/jpeg`…), and it keeps
its own copy: a card that changes later does not change old posts.

### Inputs

| Input | Default | |
|---|---|---|
| `tag` | required | The release tag, `vX.Y.Z` or `X.Y.Z`, after `tag_prefix` if one is set. `{version}` is the version without a leading `v`. |
| `tag_prefix` | empty | What comes before the version in a monorepo tag, e.g. `my-lib-php-` for `my-lib-php-v1.2.3`. See [A monorepo](#a-monorepo-one-announcement-per-package). |
| `project_name` | the repository name | Shown in the title. |
| `notes_source` | `tag` | `tag` (the annotated tag's message) or `changelog`. |
| `changelog_path` | `CHANGELOG.md` | Only for `changelog`. |
| `install_title` | `📦 Install` | Heading above the command. |
| `install_command` | empty | `{version}`, `{minor}`, `{tag}` and `{repo_url}` are replaced. Empty omits the install section. |
| `install_language` | `bash` | Highlighting for the command. |
| `buttons` | a "📝 Notes" button to the GitHub release | JSON array of `{text, url}` links or `{text, copy_text}` buttons that copy up to 256 characters, each with an optional `style`: `primary`, `success` or `danger`. They fill rows of up to 8; a nested array is a row of its own. Texts may not be empty, a url starts with `https://`, `http://` or `tg://`, and copy_text holds 1-256 characters, all checked before anything is built. In the text, url and copy_text, `{version}`, `{minor}`, `{tag}` and `{repo_url}` are replaced. `[]` for none. |
| `banner_path` | `docs/banner.png` | Used only if it exists at the tag and `banner_url` is empty; linked at the tag via raw.githubusercontent.com. |
| `banner_url` | empty | An image at a fixed `https://` URL, used instead of `banner_path`. `{repo}`, `{owner}`, `{version}`, `{minor}` and `{tag}` are replaced. See [An external banner](#an-external-banner). |
| `footer` | empty | `{version}`, `{minor}`, `{tag}` and `{repo_url}` are replaced. |
| `fold` | `always` | `always` folds every section, `auto` leaves a list of three items or fewer open, `never` leaves them all open. |
| `message_thread_id` | empty | The topic to post in, in a forum supergroup. |
| `disable_notification` | `false` | Post without a notification sound. |
| `protect_content` | `false` | Stop the message from being forwarded or saved. |
| `chat` | `announcements` | `announcements` or `test`. |
| `dry_run` | `false` | Print the message, send nothing. |

## Secrets

| Secret | Value |
|---|---|
| `TELEGRAM_BOT_TOKEN` | The token @BotFather gives you |
| `TELEGRAM_CHAT_ID` | `@channelname` for a public channel, otherwise the numeric id (`-100…` for channels and supergroups) |
| `TELEGRAM_TEST_CHAT_ID` | Optional: a chat for `chat: test` |

Create them once as **organization secrets** shared with the repositories that
announce, or as repository secrets; pass them on with `secrets: inherit`, or
name them one by one under `secrets:`. A repository secret wins over an
organization secret of the same name. Without a token and a chat id nothing is
sent and the release is unaffected, so forks stay quiet.

To get them, create a bot with [@BotFather](https://t.me/BotFather)
(`/newbot`) and add it to your channel as an administrator allowed to post
messages (or to a group as a member). To find a numeric chat id, post something
in the chat and open `https://api.telegram.org/bot<token>/getUpdates` in a
browser on your own machine; the id is under `chat.id`.

The organization must allow the workflow to run: with a restricted Actions
policy, **Settings → Actions → General** has to permit
`Pepebits/release-announce@*` (or all actions and reusable workflows).

## Trying it out

Give the caller a `workflow_dispatch` trigger as above and run it with
`dry_run` on: the job log prints the exact payload and sends nothing. Turn
`dry_run` off with `chat: test` to see it rendered in a test chat first.

The message is built before it is sent, so a failure there is a red run. Sending
is deliberately forgiving: the release is already public by then, so a Telegram
outage or a revoked bot is a warning, not a failed release. It tries again only
when it could not connect or Telegram asked it to wait: after a timeout the
message may already be posted, so it is not sent twice. If Telegram refuses
the message itself, it is sent again without the banner, then as plain text
(title, install command, a link to the notes and the buttons), with a warning
saying why. The bot token goes
to curl over stdin, so it never shows up in a process list or an error message.

## Versioning

Pin the major version, `@v1`. It moves with every compatible release; a patch
or minor release never renames an input. Pin a full tag (`@v1.0.0`) or a
commit sha to freeze it. The workflow checks out its own `scripts/` at the very
commit being called, so a pin covers everything that runs. That needs github.com
(GitHub Enterprise Server does not say which commit it is), and a private copy of
this repository only works for callers whose `GITHUB_TOKEN` can read it.

## Development

`announce.yml` holds the inputs and the steps; what they run is in `scripts/`:
`check-inputs.sh`, `build-message.sh` with the jq program `announce.jq`, and
`send.sh`. `test/run.sh` runs those same files. It builds the message
from the fixtures in `test/fixtures/` (the notes of share-stories v2.0.0,
search-builder's changelog, and two that use most of Markdown) and asserts on
the JSON, checking every message it builds against Telegram's limits: 500
blocks (list items and table rows included), 16 levels of nesting, and the
fields a list item may carry. It also runs the workflow's input check against
valid and invalid tags, buttons and options, the build step in a repository
with real tags, and the send step against a stand-in `curl` for each fallback.
It needs only `jq` 1.7, git and bash. CI runs it, calls the workflow itself with
`dry_run`, and lints the workflows and scripts with actionlint and shellcheck.

To release, rename `Unreleased` in the changelog to `## [X.Y.Z] - date`, with its
link at the foot, and merge it. Then run the **Release** workflow from the
Actions tab with that version: it runs the tests, creates the annotated tag and
the GitHub release from that section, and moves `v1`, never to an older version.
`dry_run` only checks and prints the notes. `test/release.sh` tests it.
