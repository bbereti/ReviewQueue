# ReviewQueue

A small macOS menu bar app that keeps the pull requests waiting for your review in front of you.

Human review is usually the bottleneck, and GitHub's UI makes it easy to lose track of what's
waiting on you. You forget, then someone pings you on Slack. ReviewQueue puts a count in your menu
bar, lists what's waiting and for how long, and nudges you before it goes stale.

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
- **Snooze per PR:** 3 hours, tomorrow 9:00 or Monday 9:00, from the row (hover or right-click) or
  straight from a notification. Snoozed PRs leave the badge, sit in a *Snoozed* section, and notify you
  when they're back. If the author re-requests your review, the snooze ends.
- **Onboarding and a proper Settings window** (⌘,): General, Notifications and Account tabs.

<p align="center">
  <img src="docs/onboarding.png" width="420" alt="First-launch onboarding">
  <img src="docs/settings-notifications.png" width="420" alt="Notification settings">
</p>

## Getting started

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

## How it's built

```
Core/        Swift package: GitHub GraphQL query, parsing, badge/notification/snooze rules.
             No UI. Tested with `swift test`.
App/         SwiftUI app: menu bar dropdown, Settings, onboarding, notifications, Keychain.
project.yml  XcodeGen spec. The .xcodeproj is generated and gitignored, so edit this instead.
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
