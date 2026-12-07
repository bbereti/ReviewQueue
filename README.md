# ReviewQueue

A small macOS menu bar app that keeps the pull requests waiting for your review in front of you.

Human review is usually the bottleneck, and GitHub's UI makes it easy to lose track of what's
waiting on you. You forget, then someone pings you on Slack. ReviewQueue puts a count in your menu
bar, lists what's waiting and for how long, and nudges you before it goes stale.

<p align="center">
  <a href="https://github.com/bbereti/ReviewQueue/releases/latest/download/ReviewQueue.zip">
    <img src="https://img.shields.io/badge/Download_for_macOS-000000?style=for-the-badge&logo=apple&logoColor=white" alt="Download for macOS">
  </a>
  <br>
  <sub>macOS 15 or later · Apple silicon and Intel · <a href="#install">install steps</a></sub>
</p>

<p align="center">
  <img src="docs/dropdown.png" width="400" alt="The dropdown, listing review requests by section">
</p>

## What it does

- **A badge with what's waiting on you.** It counts direct requests. Drafts and snoozed PRs don't
  count, and team requests count only if you turn that on.
- **One list, split by who was asked:** *Requested from you* and *From your teams*, oldest request first.
- **Status at a glance:** GitHub's PR icon, CI result, merge conflicts, review decision, size
  (+/−), and how long the request has waited. Click a row to open the PR.
- **Notifications:** when someone requests your review, and one reminder when a request has waited
  too long (2 days by default). Each kind can be turned off.
- **Reviewed by you:** open PRs you've already reviewed (and nobody re-requested), with your verdict
  and whether the author pushed since: *3 new commits* or *No changes*. Handy for checking whether your
  requested changes got done. These never count in the badge or notify you.
- **Old requests set aside:** requests waiting more than 20 days (configurable, or never) leave the
  badge and notifications and move to a folded section at the bottom. Usually those are abandoned PRs
  nobody will review. A re-request brings one back.
- **Snooze per PR:** for 1 hour, until tomorrow (9:00) or forever, from the row (hover or right-click)
  or straight from a notification. *Forever* is for team requests that aren't yours to review: it stays
  hidden even when the team is re-requested, and comes back only if you're asked personally. Snoozed PRs leave the badge, sit in a *Snoozed* section, and notify you
  when they're back. If the author re-requests your review, the snooze ends.
- **Review with Claude, in one click.** Hover a row and click Clawd (or right-click ›
  *Review with Claude*): a Claude Code review starts in the background with your review
  prompt (`{url} BOUNCER` by default), and nothing takes your focus. The row shows Clawd digging while it reviews, then the verdict's
  score with a LGTM / OK / NG Clawd, colored by band. Click the score to open the session in Claude. New commits on the PR mark the score *outdated*.
- **Several full reviews at once, for more confidence.** Set how many reviews each PR gets (1–3) in
  Settings › Review, or ⌃-click Clawd to pick for one PR. Each is a full, independent session in its own
  checkout. The badge shows the lowest score (`74 ×3`) and marks it `≠` when the reviews disagree by more
  than 15 points; hover for every score, right-click to open any of them.
- **Onboarding and a proper Settings window** (⌘,): General, Review, Notifications and Account tabs.

<p align="center">
  <img src="docs/onboarding.png" width="420" alt="First-launch onboarding">
  <img src="docs/settings-notifications.png" width="420" alt="Notification settings">
</p>

## Install

1. Click **Download for macOS** above, unzip, and drag **ReviewQueue** into your Applications folder.
2. Open it. macOS will block it the first time, because the app isn't signed with an Apple
   developer certificate yet. Go to **System Settings › Privacy & Security**, scroll down to
   *"ReviewQueue" was blocked*, click **Open Anyway**, and confirm. You only do this once.

   Prefer the terminal? This does the same:

   ```bash
   xattr -dr com.apple.quarantine /Applications/ReviewQueue.app
   ```

3. The welcome screen walks you through connecting GitHub and turning on notifications.

When a new version is out, a dot shows on the ··· menu and **Update to v…** installs it and relaunches.

## Building from source

Requires macOS 15+, Xcode, and [XcodeGen](https://github.com/yonaskolb/XcodeGen):

```bash
brew install xcodegen
```

Then, from the repository root:

```bash
make run    # build and launch
make demo   # launch with fake PRs, no GitHub calls or notifications
make test   # run the core logic tests
```

### Connecting GitHub

If you're signed in with the GitHub CLI (`gh auth login`), ReviewQueue uses that login and there's
nothing to set up. Otherwise, paste a personal access token with the `repo` scope during onboarding
or in Settings › Account. A pasted token is checked before it's saved, and it's stored in your Keychain.

The app only reads from GitHub. It checks every 90 seconds with a single GraphQL query.

### Reviewing with Claude

Pick where reviews run during onboarding or in Settings › Review:

- **Claude app** ([download](https://claude.ai/download)). Reviews run in the background with the
  `claude` command, so they start right away without opening anything. When one is done, clicking the
  score opens it in the app: the first time, the app imports the session (it doesn't list sessions the
  command ran by itself), and from then on it's a session like any other. While a review runs, right-click
  › *Stop Review* stops it. Without a signed-in `claude` command, each review opens in the app as a draft
  you send yourself.
- **Claude Code CLI** (the `claude` command). Reviews run headless in the background (`claude -p`).
  Clicking the score opens the session in Terminal with `claude --resume`. The CLI has its own login,
  separate from the app's; Settings shows whether it's signed in and can open `claude auth login` for you.
  Both the app option and this one need it for background reviews.
- **Off** hides the review button.

You also set:

- **The first message** of the session. `{url}`, `{number}`, `{repo}` and `{title}` are filled in.
  The default triggers a skill named *bouncer*; name any skill you like. Slash commands only work in
  background reviews: the app's links don't accept a first message starting with `/`.
- **Where your clones are.** It looks two levels deep (`~/Code` by default) for a clone whose
  `origin` is the PR's repository, and tells you how many it found.

Each review thread gets its own worktree in `~/.reviewqueue/worktrees/<owner>-<repo>-<number>` (then
`-2`, `-3`), checked out at the PR's head, so your working copy is never touched and parallel reviews
never run tests in the same folder. Git runs one job at a time per clone, so reviews of the same
repository can start together.
Re-running moves it to the newest commit. Worktrees are removed a few days after the PR leaves your list.

The PR's code isn't yours, so background reviews load only your user settings (`--setting-sources user
--strict-mcp-config`): hooks or MCP servers added in the PR's `.claude/` folder don't run. They use
auto mode, so the review can run `gh`, `git` and the tests while risky actions are blocked. Running in
the background also skips the Claude app's *Trust this workspace?* question for every new review folder;
you may still get it once when you continue a review in the app.

The score is read from the session's transcript: the last `Verdict: NN/100` the assistant wrote.
Finding sessions and transcripts reads Claude's local files, which aren't a public API and may change.

### Releasing a new version

Push a version tag. GitHub Actions runs the tests, builds a universal app, and publishes it as a
release, and the download button always points at the latest one.

```bash
git tag v0.2.0 && git push origin v0.2.0
```

## How it's built

```
Core/        Swift package: GitHub GraphQL query, parsing, badge/notification/snooze rules.
             No UI. Tested with `swift test`.
App/         SwiftUI app: menu bar dropdown, Settings, onboarding, notifications, Keychain,
             local reviews (LocalReview.swift, ReviewRun.swift).
project.yml  XcodeGen spec. The .xcodeproj is generated and gitignored, so edit this instead.
.github/     Release workflow: tag → tests → universal build → GitHub Release.
```

A few decisions that aren't obvious from the code alone:

- **Waiting time** comes from your latest `ReviewRequestedEvent`, not when the PR was opened, so a
  re-request resets the clock.
- **Team vs. direct** comes from two searches: `user-review-requested:@me` (direct only) and
  `review-requested:@me` (direct + teams). Team requests are the difference.
- **Each request is identified by PR + request time.** That one key drives reminders and snoozes, so
  a re-request naturally gets a fresh reminder and ends a snooze.
- **Menu-bar-only apps open windows behind other apps.** While Settings or onboarding is open, the
  app temporarily shows in the Dock and ⌘-Tab so its windows come to the front (`DockPresence.swift`).

## Ideas for later

- Notch notifications for new requests
- Track PRs that were only shared on Slack (paste a URL or use a hotkey)
- A section for your own PRs: changes requested, or approved and ready to merge
- Sign in through the browser (GitHub device flow) for people without the GitHub CLI

## Credits

PR and CI icons are [GitHub Octicons](https://github.com/primer/octicons) (MIT), in `App/Assets.xcassets`.
The Clawd pixel sprites in `App/Sprites` are fan art of Anthropic's Claude Code mascot. They weren't
made for this project, and ReviewQueue isn't affiliated with Anthropic.

## License

[MIT](LICENSE). Octicons are © GitHub, Inc., also under the MIT license.
