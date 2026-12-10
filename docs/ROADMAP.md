# Taskfold roadmap: Todoist parity and a premium feel (macOS + iOS)

Draft, 10 November 2026. Based on `TasskFold-MacOS@a43fca03` and `TaskFold-iOS@e09b071a`.

## 1. What I found

### Both apps already cover more than I expected
- About 90k lines of Swift on Mac and 195k on iOS (iOS includes Watch, widgets and the share extension). Each repo has about 1,200 commits.
- The existing plans (`TODOIST_PORT_PLAN.md`, `P1_PLAN.md`, `P2_PLAN.md`, `PREMIUM_MAC_PLAN.md`, `px-progress.json`) list most Todoist features as already built:
  - Inbox, Today and Upcoming
  - projects, sections and subprojects, with list and board layouts
  - labels, priorities, saved filters with a query language, and favourites
  - natural-language Quick Add with chips
  - deadlines, estimates and durations
  - advanced recurrence and multiple reminders, including location and calendar reminders
  - comments, file and audio attachments, mentions and activity
  - collaboration and assignment
  - templates, Todoist import, backup and restore
  - an hourly calendar planner and read-only EventKit calendars
  - Plan Your Day and Review This Week
  - goals and insights
  - 12 widget kinds
  - Shortcuts, the share extension, Apple Watch, voice capture and on-device AI breakdown
- Measured by feature list, Taskfold is already close to or past Todoist.

### Why it doesn't feel premium yet
1. **Work has gone into verification, not product.** The last few weeks of commits are about cold hierarchy history, opaque row reuse, custodian recovery and evidence JSON. Both repos together hold about 2,500 `docs/` entries, and `PREMIUM_MAC_PLAN.md` alone is 11.7k lines. That rigour protects data, but almost none of it is visible to someone using the app.
2. **Many features are built but not switched on.** Remote push reminders, provider calendar sign-in, older-client rollout, subtask storage migration, audio publishing and email capture are all deferred, or held behind normal-use rollout gates. To a user, a feature behind a gate doesn't exist.
3. **The UI looks functional rather than premium.** From the screenshots:
   - **Mac task inspector:** it reads like a Settings form, with toggle switches for due date, time and labels, a stepper date field showing `11/ 9/2026`, and pickers with ⌃⌄ arrows. Todoist uses inline chips and popovers here.
   - **Mac task rows:** every row always shows a flag and `…`. The metadata line is indented inconsistently (the project name is offset by a space), and the selected row in Today has low contrast (white text on light grey).
   - **iOS task rows:** each row repeats a large calendar icon with the date even inside Today. The metadata line is crowded, the top-right ⋯/+ pill and the tab bar sit heavily, and there is no visible priority or label detail.
4. **It can't be installed like a finished app.** The Mac DMG is ad hoc signed, not notarised, and ships without widgets. iPhone installation is deferred. Nothing is on TestFlight or the App Store.
5. **Process gaps for "commit and merge every update":**
   - Neither repo has CI (`.github/` is missing), so "wait for required checks" checks nothing.
   - The iOS repo is private on a free plan, so it has no branch protection.

### Remaining Todoist gaps (to confirm against Todoist's current help centre before Phase 2)
| Gap | Mac | iOS |
|---|---|---|
| Global Quick Add hotkey from any app | done ([TasskFold-MacOS#118](https://github.com/dbakp/TasskFold-MacOS/pull/118)) | n/a |
| Menu bar extra (quick add and Today) | done ([TasskFold-MacOS#118](https://github.com/dbakp/TasskFold-MacOS/pull/118)) | n/a |
| Server push reminders (cross-device, app closed) | deferred | deferred |
| Two-way Google/Outlook calendar sync | read-only, no provider IDs | same |
| Karma, streaks and vacation mode (on top of goals) | done (#122) | done (#123) |
| Spotlight indexing of tasks | done (#126) | done (#127) |
| Focus filters (show work or personal projects per Focus mode) | done (#126) | done (#127) |
| Live Activity for focus or next task | n/a | removed earlier |
| Real-time multi-device sync feel (instant, no manual ⌘R) | verify | verify |
| Installable signed builds (notarised, TestFlight) | missing | missing |

## 2. How each update is delivered

For every update:

1. **Branch.** Create the same branch name in both repos, `feat/<slug>`. Some updates only touch one platform, so that repo alone gets a PR.
2. **Implement.** Keep shared data contracts identical: models, filter AST, recurrence, ordering keys. Each repo keeps its own copy of the code, with no cross-repo dependency (as the repos already require).
3. **Check.**
   - Run `Scripts/test_core.sh` on Mac and the core tests on iOS.
   - Build both apps.
   - Visually check: screenshot the Mac app, and run the iOS app in the Simulator.
4. **Ship.**
   - Open a PR in each repo and link the two PRs to each other.
   - Merge into `main`, check that `main` contains the commit, then delete the branch.
5. **Clean up.** Do the storage cleanup that `AGENTS.md` asks for.

Updates stay small, one feature each, so each PR is easy to review.

### Orchestration: who does the work
The main session (Opus) orchestrates and does not do the bulk work itself. For each update it:
1. Writes a tight brief: goal, files, data-contract constraints, acceptance criteria, and what "done" looks like.
2. Spawns subagents to do the work, then reviews what they report and the diff before merging.

Model choice per task:
| Work | Model | Why |
|---|---|---|
| Read-only search, inventories, log and test-output triage | **Haiku** | Cheap and fast; returns conclusions, not file dumps |
| Builds, test runs, simulator screenshots, mechanical ports of a finished Mac change to iOS (or the reverse) | **Sonnet** | Reliable tool use at moderate cost |
| Feature implementation, UI redesign, sync or data-contract changes | **Sonnet**, briefed with the design tokens and acceptance criteria | Good quality per token |
| Architecture decisions, final review of risky diffs (sync, migrations, data safety) | **Opus** (the orchestrator itself) | Reserved for judgement calls |

Rules that keep this token-efficient without losing quality:
- **One subagent per repo per update.** Mac and iOS agents run in parallel when their changes are independent. Heavy builds are serialized, as `AGENTS.md` requires.
- **Short reports.** Subagents report a short summary: what changed, test results, screenshots taken, open risks. They don't paste whole files back.
- **Independent check.** The orchestrator checks every report against the actual diff and test output before merging. A subagent's "done" is a claim, not proof.
- **Optional second review.** Risky diffs get a separate review agent briefed with the code only, not the author's reasoning.

## 3. Phases

### Phase 0: reset and baseline (1 update)
- Build and run both apps. Record a baseline:
  - cold launch time
  - scroll smoothness with 2,000 synthetic tasks
  - Quick Add latency
- **Inventory every gated or deferred feature.** You decide for each one: ship, hide or cut.
- **Add a light CI workflow** that runs the core Swift tests on PRs, so merges are gated by something real.
  - This uses macOS runner minutes. The free private-repo allowance is about 200 macOS minutes a month.
  - Option: run CI on the Mac repo only, or skip CI.
- **Proposal: simplify the process rules in both `AGENTS.md` files.**
  - Replace the per-change evidence docs and the `px-progress` HTML ritual with this one roadmap checklist plus clear PR descriptions.
  - Keep the data-safety rules (never touch real data, use isolated fixtures, run storage cleanup).
  - **This needs your OK.**

### Phase 1: premium foundation (5 updates, both apps)
1. **Design tokens.**
   - One spacing, type, radius, colour and motion scale, mirrored in each repo.
   - Audit every screen against it.
2. **Task row redesign.**
   - Priority is shown only by the checkbox ring.
   - A single quiet metadata line: date only when it adds information, then project, labels and subtask count.
   - On Mac, the flag and `…` appear only on hover.
   - Fix selection contrast.
   - Use comfortable and compact densities.
3. **Task detail redesign.**
   - Mac inspector and iOS sheet use inline chip rows (date, priority, labels, reminders, project) that open popovers, with no toggles or steppers.
   - Description, subtasks and comments are laid out like Todoist's task view.
   - The iOS sheet uses detents.
4. **One Quick Add composer.**
   - Highlights date, project and label words inline as you type.
   - iOS gets a keyboard accessory bar.
   - The Mac panel looks the same as the iOS sheet.
5. **Delight pass.**
   - A completion animation, with haptics on iOS and an optional sound.
   - Undo toasts.
   - Empty states, skeleton loading and consistent spring motion.
   - Dark mode tuning, plus a check at Dynamic Type and largest text sizes.

6. **Project generator repair (Mac).** `Scripts/generate_project.py` no longer reproduces the committed Xcode project: about 280 lines differ, including the share-extension target. Fix it so new files can be added safely.
7. **Progress so far.**
   - Watch freshness locale bug fixed ([TaskFold-iOS#109](https://github.com/dbakp/TaskFold-iOS/pull/109)).
   - Design tokens added in both apps: `docs/DESIGN_TOKENS.md` and `Taskfold/Views/DesignTokens.swift`.
   - Project generator repaired ([TasskFold-MacOS#110](https://github.com/dbakp/TasskFold-MacOS/pull/110)).
   - Task row redesign ([TasskFold-MacOS#111](https://github.com/dbakp/TasskFold-MacOS/pull/111), [TaskFold-iOS#111](https://github.com/dbakp/TaskFold-iOS/pull/111)) and iOS list polish ([TaskFold-iOS#112](https://github.com/dbakp/TaskFold-iOS/pull/112)).
   - Task detail redesign ([TasskFold-MacOS#112](https://github.com/dbakp/TasskFold-MacOS/pull/112), [TaskFold-iOS#113](https://github.com/dbakp/TaskFold-iOS/pull/113)). Spec: `specs/TASK_DETAIL.md`.
   - Quick Add composer with inline highlighting and property chips ([TasskFold-MacOS#114](https://github.com/dbakp/TasskFold-MacOS/pull/114), [TaskFold-iOS#115](https://github.com/dbakp/TaskFold-iOS/pull/115)). Spec: `specs/QUICK_ADD.md`. The iOS UI-test row lookup is fixed.
   - Delight pass: completion linger and sound, daily goal toast, per-scope empty states, iOS skeleton, 5 s undo toasts ([TasskFold-MacOS#116](https://github.com/dbakp/TasskFold-MacOS/pull/116), [TaskFold-iOS#117](https://github.com/dbakp/TaskFold-iOS/pull/117)). Spec: `specs/DELIGHT_PASS.md`. Phase 1 is complete.
   - Empty-state polish follow-ups done ([TaskFold-iOS#119](https://github.com/dbakp/TaskFold-iOS/pull/119)).
   - Open: Mac UI tests sign with the personal team (push and time-sensitive entitlements stripped locally), but unattended runs need UI automation enabled without a password prompt. Three iOS UI tests fail on `main` in the task editor (assignee behind "+", estimate stepper height, completion undo).

### Phase 2: close the Todoist gaps (about 9 updates)
1. ~~Mac global Quick Add hotkey (user-configurable) and a menu bar extra with Today and quick add.~~ Done ([TasskFold-MacOS#118](https://github.com/dbakp/TasskFold-MacOS/pull/118), spec `specs/GLOBAL_QUICK_ADD.md`); a real hotkey press is still to be checked by hand.
2. ~~Real-time sync feel: live updates, sync-status indicator and no manual refresh in normal use.~~ Done ([TasskFold-MacOS#120](https://github.com/dbakp/TasskFold-MacOS/pull/120), [TaskFold-iOS#121](https://github.com/dbakp/TaskFold-iOS/pull/121), spec `specs/REALTIME_SYNC.md`); real two-device realtime still to be checked by hand.
3. Server push reminders. Turn on the existing APNs worker after your sign-off on hosted services.
4. ~~Karma or productivity score, streaks and vacation mode, built on the existing goals and insights.~~ Done ([TasskFold-MacOS#122](https://github.com/dbakp/TasskFold-MacOS/pull/122), [TaskFold-iOS#123](https://github.com/dbakp/TaskFold-iOS/pull/123), spec `specs/MOMENTUM.md`): streaks, a 0–100 Momentum score with levels, and vacation mode; the live Mac milestone toast is still to be checked by hand.
5. ~~Layout parity: list, board and calendar views for projects and Upcoming on both apps.~~ Done ([TasskFold-MacOS#124](https://github.com/dbakp/TasskFold-MacOS/pull/124), [TaskFold-iOS#125](https://github.com/dbakp/TaskFold-iOS/pull/125), spec `specs/LAYOUT_PARITY.md`): one Layout picker, boards for Upcoming, Today, labels and Inbox, and month calendars for projects and Upcoming. Drag and drop and the Mac ⌃⌘1–3 shortcuts are still to be checked by hand. Follow-up polish: compact board cards on Mac ([TasskFold-MacOS#125](https://github.com/dbakp/TasskFold-MacOS/pull/125)) and the View Options test identifiers restored on iOS 27 ([TaskFold-iOS#126](https://github.com/dbakp/TaskFold-iOS/pull/126)); `testTaskDensityAcrossViewsAndRelaunch` still expects equal row heights in compact Today.
6. ~~System integration: Spotlight indexing, Focus filters, App Intents and Shortcuts expansion, and an iOS Control Center control.~~ Done ([TasskFold-MacOS#126](https://github.com/dbakp/TasskFold-MacOS/pull/126), [TaskFold-iOS#127](https://github.com/dbakp/TaskFold-iOS/pull/127), spec `specs/SYSTEM_INTEGRATION.md`): Spotlight for tasks and projects, a view-only Focus filter, 9 App Shortcuts, and Open Today and Focus timer controls. A real Focus mode, Siri and the controls with the app closed are still to be checked on a device.
7. iOS Live Activity for a running focus session or the next timed task.

### Phase 3: decide the half-finished advanced work
Finish, hide or cut each of these:
- ~~subtask storage migration~~ Done 12 November 2026: server deployed and switches on ([Mac #138](https://github.com/dbakp/TasskFold-MacOS/pull/138), [iOS #140](https://github.com/dbakp/TaskFold-iOS/pull/140)). Archive cleanup and restore stay off. Native signed-in acceptance is still open.
- ~~audio comment publishing (personal)~~ Done 12 November 2026: hosted setup run, migration applied, both functions active with the right gateway checks, maintenance cron every 15 minutes, personal audio and audience review on; rolled-back hosted acceptance passed on the live setup ([Mac #142](https://github.com/dbakp/TasskFold-MacOS/pull/142), [iOS #144](https://github.com/dbakp/TaskFold-iOS/pull/144)). Team audio and restoration stay off. Real microphone recording and playback still need a device test.
- ~~team workspaces~~ Done 12 November 2026: server switches on stage by stage (team setup, native reads, task edits, project adoption, task types, template library) with rolled-back SQL acceptance after each ([Mac #141](https://github.com/dbakp/TasskFold-MacOS/pull/141), [iOS #143](https://github.com/dbakp/TaskFold-iOS/pull/143)). Team audio publishing, audio restoration and file uploads stay off, and team invitations send no email. Multi-device signed-in acceptance is still open.
- ~~webhooks and API~~ Done 12 November 2026: hosted setup run (secrets, Vault worker token, four functions, dispatch cron); database, transport and deployed-function acceptance all passed ([Mac #140](https://github.com/dbakp/TasskFold-MacOS/pull/140), [iOS #142](https://github.com/dbakp/TaskFold-iOS/pull/142)). Security review found no defects.
- ~~email capture~~ Skipped (your decision, 12 November 2026): it needs an inbound mail provider and domain. It stays hidden and its server parts stay off and undeployed.
- physical geofence delivery: code complete; needs one walk-past test on a real iPhone once a new build is installed (the simulator cannot fire region monitoring).

I'd finish the subtask migration, because it protects data. The rest should ship only if you actually want them.

### Phase 4: beyond Todoist (secondary)
- ~~A Things-style "This Evening" slot and a "Someday" list.~~ Done: [Mac #128](https://github.com/dbakp/TasskFold-MacOS/pull/128), [iOS #129](https://github.com/dbakp/TaskFold-iOS/pull/129). State lives in `view_orders` rows; no schema change.
- ~~A Structured or Sunsama-style daily time-blocking flow, built on the existing hourly planner.~~ Done: [Mac #130](https://github.com/dbakp/TasskFold-MacOS/pull/130), [iOS #131](https://github.com/dbakp/TaskFold-iOS/pull/131). Guided Plan your day (triage, estimate, Fit my day, done) and an end-of-day shutdown.
- ~~A TickTick-style habit tracker and a Pomodoro timer that reuses Focus sessions.~~ Done: [Mac #131](https://github.com/dbakp/TasskFold-MacOS/pull/131), [iOS #132](https://github.com/dbakp/TaskFold-iOS/pull/132). Habits read history from completed occurrences; the Pomodoro cycle stays on the device.
- ~~On-device Apple Intelligence: capture a voice note as several tasks, or get a smart reschedule of overdue work.~~ Done: [Mac #133](https://github.com/dbakp/TasskFold-MacOS/pull/133), [iOS #134](https://github.com/dbakp/TaskFold-iOS/pull/134). Brain dump (model splits text only; Quick Add parses) and smart reschedule (deterministic plan, optional model notes). The real model path is untested: the model isn't downloaded on the build Mac.

### Hardening, Watch and UI tests (12–13 November 2026)
- **Edge functions:** `supabase/config.toml` now pins `verify_jwt` for all 15 repo functions, and the TLS test certificate is fixed; 451 Deno tests pass ([Mac #145](https://github.com/dbakp/TasskFold-MacOS/pull/145), [iOS #147](https://github.com/dbakp/TaskFold-iOS/pull/147)).
- **Siri and Shortcuts:** the five intents that read or change tasks now require an unlocked device ([Mac #146](https://github.com/dbakp/TasskFold-MacOS/pull/146), [iOS #149](https://github.com/dbakp/TaskFold-iOS/pull/149)).
- **Apple Watch:** glance, complication, habits, Focus and smarter Quick Add; 119 Watch tests pass ([iOS #148](https://github.com/dbakp/TaskFold-iOS/pull/148)). The Watch app is not yet embedded in the iPhone app; that comes with distribution.
- **UI suites:** a webhook test fixture had taken over every UI-test launch once webhooks shipped; fixed in both apps ([Mac #147](https://github.com/dbakp/TasskFold-MacOS/pull/147), [iOS #150](https://github.com/dbakp/TaskFold-iOS/pull/150)). Team and email UI tests now skip outside their isolated hosts. Unattended Mac UI automation works.
- **UI test repair (13 November):** iOS 91 failing → 57 pass, 16 skip on reserved hosts, 18 fail ([iOS #152](https://github.com/dbakp/TaskFold-iOS/pull/152)). Mac 47 failing → 14 pass, 2 skip, 31 fail ([Mac #149](https://github.com/dbakp/TasskFold-MacOS/pull/149)). Causes: state leaking between tests, stale lookups after the redesign, macOS 27 accessibility changes; app fixes for 44 pt editor chips, Settings opening on macOS 27 and Todoist count rows.
- **UI test repair, second pass (13 November):** iOS down to 3 failing, all landscape calendar/menu layouts at the largest text size ([iOS #154](https://github.com/dbakp/TaskFold-iOS/pull/154), [#155](https://github.com/dbakp/TaskFold-iOS/pull/155)). Mac 31 → 28 pass, 1 skip, 2 fail, confirmed by a separate run ([Mac #151](https://github.com/dbakp/TasskFold-MacOS/pull/151)). Real causes fixed: Mac launch navigation reset, local-mode subtasks routed to server-only paths, "+" property menus missing from accessibility, count rows losing their value; the completion-cycle fixture lacked a task generation baseline (Core, both apps). Mac drags work with `click(forDuration:thenDragTo:)`; `press` sends no events on macOS 27.
- **UI tests, final pass (13 November):** all previously failing UI tests now pass. Mac: Inbox review's Move menu items were hidden from accessibility (app fix) and a section header lookup was stale ([Mac #153](https://github.com/dbakp/TasskFold-MacOS/pull/153)). iOS: test-only fixes for the weekday menu swipe, landscape month/year scrolling and short calendar periods pinned by a launch argument ([iOS #157](https://github.com/dbakp/TaskFold-iOS/pull/157)); a 37-test calendar/landscape regression run found and fixed the last 3. The Mac Focus alerts test still skips until notifications are allowed for the dev build.

### Security and standout features (13–14 November 2026)
- **Security review (Fable, read-only):** no critical findings, no secrets in either repo or its history, RLS on every table, hosted and repo migrations match (232). Two high findings need you (see decision 5).
- **Client hardening, done:** link previews always show the real host and only auto-fetch for your own unshared tasks; 10-character passwords and re-authentication to change one; Mac session in the data-protection Keychain with migration; iOS file sharing removed from Release; test launch arguments compiled out of Release ([Mac #156](https://github.com/dbakp/TasskFold-MacOS/pull/156), [iOS #160](https://github.com/dbakp/TaskFold-iOS/pull/160)).
- **Server hardening, deployed (13–14 November 2026; confirmed on hosted 21 November):** migration `20261113090000_server_security_hardening` is applied (the public avatar listing policy is gone), and `check-due-tasks`, `delete-account`, `import-todoist` and the webhook functions were redeployed ([iOS #158](https://github.com/dbakp/TaskFold-iOS/pull/158), [Mac #154](https://github.com/dbakp/TasskFold-MacOS/pull/154)). `CRON_SECRET`'s length cannot be read back; rotating it to 32+ characters stays with you.
- **Capacity ring, done:** the hourly planner header shows planned vs free time, with a confirmed, undoable Fit my day ([Mac #155](https://github.com/dbakp/TasskFold-MacOS/pull/155), [iOS #159](https://github.com/dbakp/TaskFold-iOS/pull/159)).
- **Standout features, done (14 November):**
  - Mac menu bar now/next with an optional menu bar title, and a ranked ⌘K command bar ([Mac #157](https://github.com/dbakp/TasskFold-MacOS/pull/157), [iOS #161](https://github.com/dbakp/TaskFold-iOS/pull/161)). Mac UI tests for it still need a run on an unlocked Mac.
  - Privacy screen with code-backed claims, and "On device" badges on AI actions ([Mac #159](https://github.com/dbakp/TasskFold-MacOS/pull/159), [iOS #163](https://github.com/dbakp/TaskFold-iOS/pull/163)).
  - Siri and Spotlight: Open task, Move to tomorrow or a date, Complete and Focus on a named task; locked-device gate ([Mac #160](https://github.com/dbakp/TasskFold-MacOS/pull/160), [iOS #164](https://github.com/dbakp/TaskFold-iOS/pull/164)).
  - Actual time from Focus sessions: "Spent" on tasks, an estimate-vs-actual insight and a planning hint; stored in `view_orders`, no schema change ([Mac #161](https://github.com/dbakp/TasskFold-MacOS/pull/161), [iOS #165](https://github.com/dbakp/TaskFold-iOS/pull/165)).
  - Handoff between devices (IDs only) and a Watch "Next task" complication ([Mac #162](https://github.com/dbakp/TasskFold-MacOS/pull/162), [iOS #166](https://github.com/dbakp/TaskFold-iOS/pull/166)). Watch "Start focus" runs on the Watch only for now.
  - Weekly review: Inbox, slipped tasks, estimates, projects without a next action, Someday, next week ([Mac #165](https://github.com/dbakp/TasskFold-MacOS/pull/165), [iOS #169](https://github.com/dbakp/TaskFold-iOS/pull/169)).
  - Show time blocks in Calendar: opt-in, one-way, into a "Taskfold" calendar; excluded from busy time ([Mac #166](https://github.com/dbakp/TasskFold-MacOS/pull/166), [iOS #170](https://github.com/dbakp/TaskFold-iOS/pull/170)).
  - Dependencies lite ("blocked by", "waiting on") is deployed: migration `20261114120000_task_dependencies_lite` is on hosted and both apps have the Dependencies section (confirmed 21 November). Live Activities stay removed, as you decided on 14 September.
- **Not building:** notes/wiki, chat, CRM, Gantt or billing, cloud AI that moves tasks without asking, social feeds, web or Android clients for now.

### A lighter Mac (19 November 2026)
- **Done (design review mac-r1, recommended options 1–8):** grey sidebar glyphs with only Today crimson, a sidebar foot with the account chip and a "⋯" tools menu, toolbar reduced to View, search, New task and the inspector, Fraunces titles in the content, Compact 32 pt rows by default, crimson only for acting, overdue and P1, the inspector as a note card with "Add ⌄", one Quick Add panel, Settings as a native form with the system tint ([Mac #196](https://github.com/dbakp/TasskFold-MacOS/pull/196), [#197](https://github.com/dbakp/TasskFold-MacOS/pull/197), [#198](https://github.com/dbakp/TasskFold-MacOS/pull/198); this roadmap note: [iOS #210](https://github.com/dbakp/TaskFold-iOS/pull/210)).
- **Fixed on the way:** the menu bar extra's `TimelineView` label looped at launch (100% CPU); the account menu printed over the sidebar's last rows; the preview fixture still wrote retired JSON subtasks.
- **Done (owner decision 9, 20 November 2026):** the day ring leads Today's header at 72 pt, Plan ⌘P opens a tray to drag tasks into the ring, an overbooked day offers Fix it…, and a day without estimates stays quiet ([Mac #212](https://github.com/dbakp/TasskFold-MacOS/pull/212), shared Core [iOS #224](https://github.com/dbakp/TaskFold-iOS/pull/224)). iPhone has the same ring: a 60 pt ring beside the title, a Plan your day sheet (tap to plan, or hold and drag onto the ring) and Fix it… ([iOS #226](https://github.com/dbakp/TaskFold-iOS/pull/226)). Apple Watch shows the ring at the top of Today and as complications ([iOS #228](https://github.com/dbakp/TaskFold-iOS/pull/228)); iPad plans beside Today with the Mac's header ([iOS #229](https://github.com/dbakp/TaskFold-iOS/pull/229)).

### iPad space (designer's top 5, 20 November 2026)
- [x] Lists in a 720 pt reading column with one-line rows; Habits 720 pt, Browse 640 pt; Today's empty toolbar band removed ([iOS #231](https://github.com/dbakp/TaskFold-iOS/pull/231)).
- [x] Boards at 300 pt columns, so about three show at once ([iOS #231](https://github.com/dbakp/TaskFold-iOS/pull/231)).
- [x] The task editor opens at form size from everywhere ([iOS #231](https://github.com/dbakp/TaskFold-iOS/pull/231)).
- [x] Calendar: a 7-day week time grid, month cells with titles, and side columns for the selected day in landscape ([iOS #230](https://github.com/dbakp/TaskFold-iOS/pull/230), Core [Mac #215](https://github.com/dbakp/TasskFold-MacOS/pull/215)).
- [x] Settings and Weekly review at 640 pt ([iOS #231](https://github.com/dbakp/TaskFold-iOS/pull/231)).
- [x] A task detail pane beside the list on wide iPads (380 pt, like the Mac's inspector; saves as you go; team text saves on leaving the field), and large titles over the reading column ([iOS #233](https://github.com/dbakp/TaskFold-iOS/pull/233)).
- [x] Calendar: swipe between weeks, drag all-day tasks onto an hour and back, and a daylight-saving fix for the week grid ([iOS #232](https://github.com/dbakp/TaskFold-iOS/pull/232), Core [Mac #217](https://github.com/dbakp/TasskFold-MacOS/pull/217)).
- [x] One sidebar in every orientation instead of the portrait top tab bar: Today, Inbox, Upcoming, Calendar, Browse and Projects; overlays below 1100 pt; "+" in the toolbar; ⌘1–4 as on the Mac ([iOS #234](https://github.com/dbakp/TaskFold-iOS/pull/234)).
- [x] Esc closes the task pane and the overlay sidebar, and the left-edge swipe opens the sidebar everywhere, Calendar included; on a pushed board it is Back. Proven in the Simulator with UIKit's Escape input (⌘.); a physical Esc key is not ([iOS #240](https://github.com/dbakp/TaskFold-iOS/pull/240)).
- [x] Sections keep their place when switching: scroll, Calendar's week and mode, an Upcoming board, the detail pane and the Plan tray; Inbox is its own iPad section. Pushed Browse screens come back rebuilt (scroll resets) and Someday, Habits and All tasks return to Browse's first screen ([iOS #236](https://github.com/dbakp/TaskFold-iOS/pull/236)).
- [x] Favorites, Projects, Filters and Labels in the sidebar in the Mac's order: collapsible, hidden when empty, lazy for hundreds of rows ([iOS #237](https://github.com/dbakp/TaskFold-iOS/pull/237)).
- [x] Mac inspector: a team task's title and notes save on leaving the field, Return, switching tasks, closing and quit, not on each typing pause ([Mac #219](https://github.com/dbakp/TasskFold-MacOS/pull/219)).
- [x] Browse no longer sits about 22 pt lower than the other lists in the split view; dark-mode sidebar captures taken ([iOS #261](https://github.com/dbakp/TaskFold-iOS/pull/261)).


### Full signed UI suite (21–22 November 2026)
- Simulator builds were unsigned, so every Keychain read failed (-34018): Keychain features went untested and a false "Account removal paused" banner showed everywhere. Simulator runs are now ad hoc signed, and the whole UI suite (977 tests, plus the reserved team, p1, adoption, heading and removal hosts) was run signed and every failure root-caused.
- **App bugs fixed:**
  - False removal banner when the Keychain is locked or unreadable; retries after unlock ([iOS #239](https://github.com/dbakp/TaskFold-iOS/pull/239), [Mac #221](https://github.com/dbakp/TasskFold-MacOS/pull/221)). Removal banner usable at the largest text, and no empty 250 pt band above every screen ([iOS #242](https://github.com/dbakp/TaskFold-iOS/pull/242), [Mac #222](https://github.com/dbakp/TasskFold-MacOS/pull/222)).
  - Photo picker froze the editor at 100% CPU ([iOS #245](https://github.com/dbakp/TaskFold-iOS/pull/245), [Mac #223](https://github.com/dbakp/TasskFold-MacOS/pull/223)).
  - Calendar collapse left hidden controls tappable ([iOS #243](https://github.com/dbakp/TaskFold-iOS/pull/243)).
  - A drag that starts on a block now scrolls the week grid and Day view; hold-then-drag still moves, a still hold opens the menu; the all-day Schedule button is reachable in landscape ([iOS #247](https://github.com/dbakp/TaskFold-iOS/pull/247)).
  - Optional server reads (Undo discovery, place drafts) wait while a team action awaits review ([iOS #248](https://github.com/dbakp/TaskFold-iOS/pull/248), [Mac #224](https://github.com/dbakp/TasskFold-MacOS/pull/224)).
  - Print and CSV kept no rows under a heading ([iOS #249](https://github.com/dbakp/TaskFold-iOS/pull/249), [Mac #225](https://github.com/dbakp/TasskFold-MacOS/pull/225)).
  - Bulk-assign sheet: the bottom search bar swallowed taps on the last rows ([iOS #252](https://github.com/dbakp/TaskFold-iOS/pull/252)).
  - Reminder rows read as one run-on label; Project pulse and Shared drafts hidden without an account; the team cache rewritten on every launch ([iOS #253](https://github.com/dbakp/TaskFold-iOS/pull/253), [#256](https://github.com/dbakp/TaskFold-iOS/pull/256), [Mac #226](https://github.com/dbakp/TasskFold-MacOS/pull/226)).
  - Shared repeat lost its private draft; shared label chips showed personal labels ([iOS #254](https://github.com/dbakp/TaskFold-iOS/pull/254), [Mac #227](https://github.com/dbakp/TasskFold-MacOS/pull/227)).
- **Tests brought up to date** with the redesigns (Settings and Browse below the fold, Reminders sheet, Text style menu, template library, child rows, iOS 27 Safari and Maps) and two expired date fixtures ([iOS #238](https://github.com/dbakp/TaskFold-iOS/pull/238), [#241](https://github.com/dbakp/TaskFold-iOS/pull/241), [#244](https://github.com/dbakp/TaskFold-iOS/pull/244), [#246](https://github.com/dbakp/TaskFold-iOS/pull/246), [#250](https://github.com/dbakp/TaskFold-iOS/pull/250), [#251](https://github.com/dbakp/TaskFold-iOS/pull/251), [#255](https://github.com/dbakp/TaskFold-iOS/pull/255), [#257](https://github.com/dbakp/TaskFold-iOS/pull/257), [#258](https://github.com/dbakp/TaskFold-iOS/pull/258)).
- [ ] Not proven: importing the recovery file through the Files picker (the Simulator never opens the app's folder; the export is proven), and the cold widget completion on the reserved widget host.
- [ ] Owner: two stale test apps on the shared Simulator (`com.dbakp.taskfold.finalflow`, `.signinpreview`) claim `taskfold://` and break deep-link tests there; removing them deletes their demo data.
- [x] The last 18 team-host failures (template library headings, rich workflow and source selection) fixed after the child-row cutover; 11/11 on the editor host and 8/8 on the heading host ([iOS #260](https://github.com/dbakp/TaskFold-iOS/pull/260), [Mac #229](https://github.com/dbakp/TasskFold-MacOS/pull/229)).
- [x] Follow-ups: Shared drafts reachable on Mac without an account ([Mac #230](https://github.com/dbakp/TasskFold-MacOS/pull/230)); no empty scroll view at accessibility text sizes ([iOS #262](https://github.com/dbakp/TaskFold-iOS/pull/262)).

### Mac speed (30 November – 1 December 2026)
Measured on an isolated build with 1,997 demo tasks.
- [x] Clicking a task: 390 to 127 ms in Release, 787 to 142 ms in Debug. A menu-bar setting no longer saves on every click, rows redraw only when they change, and task lookups and Today's done count are memoised ([Mac #231](https://github.com/dbakp/TasskFold-MacOS/pull/231), [iOS #263](https://github.com/dbakp/TaskFold-iOS/pull/263)).
- [x] Switching sections: 4–9 s down to 0.37–0.81 s in Release. The list builds about 20 rows instead of all of them, and per-row work waits until a row is shown ([Mac #232](https://github.com/dbakp/TasskFold-MacOS/pull/232), [#233](https://github.com/dbakp/TasskFold-MacOS/pull/233)).
- [x] No late 8 pt shift to the left when a section opens; dates form one column; notes line up with the title; no crash when switching while the inspector opens (the inspector no longer slides).
- [x] Tried and not shipped: replacing the list with an NSTableView or a LazyVStack. Neither beat the current list in Today or Upcoming (branch `native-task-table`, no PR).
- [x] The toolbar is no longer rebuilt on every switch, the Today header no longer measures a sentence at zero width, and the Today ring is memoised. Revisiting Today: 0.80 to 0.43 s; Upcoming: 0.78 to 0.48 s; other sections 0.35–0.44 s, all in Release ([Mac #235](https://github.com/dbakp/TasskFold-MacOS/pull/235)).
- [x] Task rows drawn with AppKit, behind `mac.taskListEngine=appkit` (off by default, so nothing changes yet). Section switches in Release: Inbox 0.38 to 0.14 s, All 0.38 to 0.14, project 0.35 to 0.12, label 0.31 to 0.11, Today 0.40 to 0.19, Upcoming 0.45 to 0.17 (revisits, same session). Row heights match the List exactly and captures in light and dark differ only by sub-pixel glyph placement; the list UI tests give the same results as the List ([Mac #237](https://github.com/dbakp/TasskFold-MacOS/pull/237)).
- [x] AppKit rows are on by default (`defaults write com.dbakp.taskfold.mac mac.taskListEngine list` brings back the List). Tried by hand with the real pointer against the List on an isolated build: drag to reorder (and from one day to another in Upcoming), drag one or several rows onto a sidebar project or Today, every context-menu action, two-finger swipes, Today's crease and flight to the ring (and the Reduce Motion fade), ⌘ and ⇧ selection, arrow keys, Delete, double-click, Roomy density and full notes at accessibility text sizes. Fixed on the way: a checked row vanished at once in Today and Upcoming in both engines, so the fold and the flight never played; a drop within the top half of a row landed below it; selected rows are crimson with white ink while the list has focus and grey with dark ink otherwise (Someday's selected row was dark ink on crimson) ([Mac #239](https://github.com/dbakp/TasskFold-MacOS/pull/239)).
- [ ] Owner: a Keychain dialog ("Taskfold P0 Test wants to use …") blocks 8 Mac list UI tests until answered.

### Mac task design (1 December 2026)
Owner decisions on the Mac task UI (design review `mac-task-ui`), Mac only; iOS and the iPad pane are unchanged ([Mac #242](https://github.com/dbakp/TasskFold-MacOS/pull/242)).
- [x] A click only selects. Double-click, Return or ⌘E opens the task's details in a 440 pt popover anchored to its row (flips above near the screen bottom, scrolls past 70% of the screen); the same content as the old inspector, autosaved. Esc closes it and returns to the row, a second Esc clears the selection; Space still completes. ⌘↓ and ⌘↑ move the popover to the next or previous task (no menu or app binding used them); ⌘O or dragging it off opens a floating window.
- [x] Several tasks selected: a 360 pt batch editor anchored to the Details button (Return, the button, or "Edit N Tasks…" in the context menu) with When, Deadline, Estimate total, Priority, Project and Labels showing the shared value or "Mixed", Complete N, Duplicate and a confirmed Delete. It replaces the Form-based panel.
- [x] Toolbar: a Details (ⓘ) button, dimmed with "Select a task to see its details" when nothing is selected and a count badge for several; the stored inspector preference is gone. Calendar keeps its "Show Day Panel" pane toggle. A labelled "+ New Task" capsule sits before it and becomes a round "+" under 700 pt. An inline "New task" row ends every list and section and opens Quick Add pre-filled.
- [x] Works with the AppKit rows (default) and the List fallback. Section switches in Release are unchanged (revisit medians 128–182 ms). The 17 list UI tests: 12 pass, 2 fail as on main (Inbox review, project board), 3 skipped; tests that assumed click-opens-inspector now double-click or press Return.
- [x] Isolated Debug launches (preview, UI-test and capture flags) keep the recovery key in a sandbox file instead of the Keychain, so no access prompt blocks the editor ([Mac #241](https://github.com/dbakp/TasskFold-MacOS/pull/241)).
- [x] Polish after #242: the batch editor's "Mixed · …" values stay on one line and truncate at the tail ("Mixe/d" wrap fixed). The grey light-mode popover was a capture artefact (the per-window CGWindowListCreateImage composite has no backdrop for the vibrancy material); true on-screen captures show the near-white popover, and `Scripts/capture_onscreen.sh` now takes them ([Mac #244](https://github.com/dbakp/TasskFold-MacOS/pull/244)).
- [x] Popover polish: the task and batch popovers are a solid surface (white, or #2C2629 in dark) including the arrow, so crimson selected rows no longer bleed through, and the title, batch header and property values use primary ink ([Mac #245](https://github.com/dbakp/TasskFold-MacOS/pull/245)).
- [x] Search sits after Details in the toolbar. Checked 4 December: the approved mockup (`design-review/mac-daily/mockup.html`) also puts Search last, so the app already matches; no change.
- [x] UI tests no longer click the old "Inspector" button: the reminder, recurrence and bulk-deadline tests pass on the details popover, and the runner-only live tests now open details with Return ([Mac #266](https://github.com/dbakp/TasskFold-MacOS/pull/266)).
- [x] Fixes after first daily use: the widgets banner no longer shows on builds without an App Group, such as the unsigned local Release build ([Mac #246](https://github.com/dbakp/TasskFold-MacOS/pull/246)); day headers and "nothing planned" lines in the AppKit list no longer clip, because their hosting view always fills the row ([Mac #247](https://github.com/dbakp/TasskFold-MacOS/pull/247)).

### Next: a Mac you'd choose over Todoist every day, then iPhone and iPad (agreed 2 December 2026)
Goal: make the Mac app the owner's daily driver at a world-class level, then bring that quality to iPhone and iPad. Steps run in the owner's order: A, B, C, D, then E.
- [x] **A. Design review of the rest of the Mac app** (`design-review/mac-daily`): fresh on-screen captures, then the designer reviews Quick Add, the sidebar, the Today header, Calendar and Settings against Todoist and Things. One mockup page with ranked suggestions; the owner picks. Nothing is built in this step.
- [x] **B. Build the owner's picks**, one PR per area, in the order chosen. The everyday Release app is rebuilt after each one once the owner has quit it.
  - Owner picked all ten suggestions and every bug fix; open questions follow the designer (`design-review/mac-daily/designer-review.md`, "Owner decisions").
  - [x] Calendar: Month in dark no longer collapses (plain rows instead of a lazy grid), Week always shows 7 days with compact cards, Day · Week · Month · Year with 3 and 5 Days in the View menu, day-month titles, quieter Day blocks with "+30m" on hover, Inbox dots in ink, no stray "…" in day-panel rows ([Mac #249](https://github.com/dbakp/TasskFold-MacOS/pull/249)).
  - [x] Settings: five toolbar tabs (new Reminders; Import and Invitations inside Account), the window fits each tab up to 720 pt, one row of accent circles ([Mac #250](https://github.com/dbakp/TasskFold-MacOS/pull/250)).
  - [x] Today header: the estimates hint sits beside the ring, Plan is a capsule, Overdue has Reschedule, the second "Today" reads "Planned"; Inbox rows no longer sit 24 pt further right than Today ([Mac #251](https://github.com/dbakp/TasskFold-MacOS/pull/251)).
  - [x] Sidebar: one-row "On this Mac · Sign In…" footer, Today's overdue in a crimson capsule, Labels chevron always shown, no count on All tasks; Fraunces now ships in generated projects and is registered at launch ([Mac #252](https://github.com/dbakp/TasskFold-MacOS/pull/252)).
  - [x] `capture_onscreen.sh` captures the probe's windows by ID, never a screen area; a screen-area capture had picked up the owner's other apps ([Mac #253](https://github.com/dbakp/TasskFold-MacOS/pull/253)).
  - [x] Quick Add: property bar with ghost Date / Priority / Labels / ⋯, underlined parsed words, panel under the toolbar with a light scrim, readable "⌘⏎ Add another", AutoFill off, and a fix for letters swapping when typing fast ([Mac #254](https://github.com/dbakp/TasskFold-MacOS/pull/254)).
  - [x] Follow-ups: Calendar and Weekly Review use the Quick Add overlay; Settings controls follow the system accent ([Mac #257](https://github.com/dbakp/TasskFold-MacOS/pull/257)); the selected Settings tab now follows it too, through Taskfold's own tab strip, while the main window stays crimson ([Mac #263](https://github.com/dbakp/TasskFold-MacOS/pull/263)). The everyday Release app was rebuilt on 2 December.
- [x] **C. Make the new task design solid** ([Mac #258](https://github.com/dbakp/TasskFold-MacOS/pull/258)): the old inspector-pane tests now open the details popover or batch editor; the tests that failed on main were stale after the redesigns, except `testProjectListNestsChildren`, a real bug (nested lists drew children flat with a redundant parent line), now fixed. 22 of 23 touched tests pass. #241 removed the Keychain dialog. Search stays last: macOS pins the system search field at the trailing edge.
  - [x] Leftovers: compact Calendar cards take arrow keys and Return after a click ([Mac #260](https://github.com/dbakp/TasskFold-MacOS/pull/260), [#261](https://github.com/dbakp/TasskFold-MacOS/pull/261)); the Weekly Review window is titled "Weekly Review"; ⌥⌘→ and ⌥⌘← indent and outdent from the list on any keyboard layout, next to ⌘] and ⌘[ ([Mac #265](https://github.com/dbakp/TasskFold-MacOS/pull/265)).
- [x] **D. Bring the new design to iPhone and iPad** (design review `design-review/ios-daily/`, mockup approved 2 December with the designer's defaults):
  - [x] Settings: one account row, ink icons, the Mac's section order; Calendar: Inbox in ink, palette colours, day-month titles; iPad Calendar Day · Week · Month · Year with 3/5 days in ⋯, plus search; iPad no longer says "iPhone"; label chips in ink ([iOS #277](https://github.com/dbakp/TaskFold-iOS/pull/277)).
  - [x] Inline "New task" rows and "+ Add to Friday" on empty Upcoming days; Quick Add with underlined words, ghost chips and an iPad card under the toolbar; Today header with Plan capsule, "Planned" and "Reschedule"; one estimate format ([iOS #278](https://github.com/dbakp/TaskFold-iOS/pull/278)).
  - [x] iPad: crimson selection with white ink (grey while editing in the pane), overdue capsule on Today, a 400 pt details popover where the pane doesn't fit, an "Edit N" batch popover, a labelled "+ New Task" at 1100 pt and wider, and the sidebar focus outline removed ([iOS #279](https://github.com/dbakp/TaskFold-iOS/pull/279)).
  - [x] Combined check: all four pre-merge differences right on main; Calendar and Weekly Review use the new Quick Add; device wording everywhere; popover UI tests; iPhone 11 passed / 3 skipped, iPad 18 passed ([iOS #280](https://github.com/dbakp/TaskFold-iOS/pull/280)).
  - [x] The iPhone Quick Add placeholder uses the secondary label colour, readable on the system glass sheet ([iOS #282](https://github.com/dbakp/TaskFold-iOS/pull/282)).
  - [x] Leftovers: a UI test for Weekly Review's Quick Add; on iPad one tap on another row closes the details or "Edit N" popover and acts on that row (a UIKit pass-through helper); 13-inch landscape captures come out upright ([iOS #284](https://github.com/dbakp/TaskFold-iOS/pull/284)).
  - [ ] Not yet seen on a real iPad or iPhone.
- [ ] **E. Owner items, together** (deferred by the owner on 3 December): server push reminders (hosted switch-on), the walk-past geofence test on a real iPhone, and whether to rebuild or drop the iOS Live Activity.

### Phase 11: world-class, not just complete (approved 3 December 2026 with all of the designer's defaults)
Positioning: "Things-level craft, Todoist-level power, and an assistant that plans with you, privately, on Apple devices." Design review and mockups: `design-review/phase-11/` (`designer-review.md`, `mockup.html`). The test for every feature: would you pick Taskfold over Todoist because of it? Mac first, then iPhone and iPad; shared Core files byte-identical in both repos; one PR per repo per step; the everyday Release Mac app is rebuilt after each Mac merge once the owner has quit it.

**Ranked features (designer's ranking)**
1. **Schedule my day, linked two ways to Apple Calendar.** A proposal drawn as hatched blocks in the free gaps of the Day view; drag to adjust, Apply as one undo. Through EventKit, so Google and Outlook accounts already on the device work without OAuth. Moving a block moves the task; completing a task marks its event "✓"; a meeting landing on a block shows an overlap notice with Re-fit. Builds on `DayPlan` and the existing one-way "Show time blocks in Calendar".
2. **Taskfold for AI agents (MCP), Mac.** A helper inside the app that Claude Desktop, Claude Code and other local agents start. Per-agent permissions (Read and Add on by default; Change and Complete opt-in; Delete never offered) and per-project scope, an activity log with Undo, and a quiet agent tag on tasks an agent touched. Nothing goes through Taskfold's servers; the Settings copy says that the agent's own cloud sees what it reads. Builds on `AutomationScope`. iPhone and iPad are served by App Intents for now.
3. **Talk it out: live on-device voice capture.** Task cards form while you speak, with dates and projects parsed live; Add all as one undo. On-device speech only, never a server fallback. Builds on Brain dump and the Quick Add parser.
4. **Switch in one minute.** Import from Apple Reminders, TickTick (CSV) and Things (Mac, through Apple Events), next to the existing Todoist import: one sheet, a preview of what maps to what, one undo, and re-import without duplicates.
5. **Your day at a glance.** A morning card and a wrap-up card on Today, computed facts only (no model): what's due, meetings, what to drop, "Plan it".
6. **Siri and Live Activity.** Interactive Siri results for Add and "What's left today"; a Live Activity rebuilt for running focus sessions only.
7. **Three craft moments.** The day ring closes with a two-note sound, completed rows fold away, and a better empty Today.

**Cut from this phase:** a chat panel; silent automatic re-arranging of the day when a meeting lands; a local MCP server on iOS; a separate evening review (Shutdown exists); an iPhone Duo layout (one acceptance check only); voice corrections, AI time estimates and multi-day scheduling (later).

**Build steps**
- [x] 11.1 Core (both): schedule proposal and calendar link (`SchedulePlan.swift`, `CalendarLink.swift`), 41 unit tests, no UI ([Mac #269](https://github.com/dbakp/TasskFold-MacOS/pull/269), [iOS #287](https://github.com/dbakp/TaskFold-iOS/pull/287)). Rules: a task changed in Taskfold wins over a moved event; a completed task is left alone if its event is deleted; the platform layer saves the link ledger only after applying, and reconciles only after a successful calendar read.
- [x] 11.2 Mac: Schedule my day on the Day view (button and ⌥⌘S): hatched proposed blocks, 5-minute drag, ↑/↓ and ⌫, a 280 pt proposal panel with "Didn't fit", Apply as one undo, the empty, nothing-fits and calendar-denied states ([Mac #271](https://github.com/dbakp/TasskFold-MacOS/pull/271)). The grid keeps its 64 pt hours.
  - [x] Follow-ups: overlapping blocks and meetings now sit side by side; Edit ▸ Undo and ⌘Z did not revert Apply (SwiftUI's focus proxy has no undo manager), now they fall back to the window's ([Mac #272](https://github.com/dbakp/TasskFold-MacOS/pull/272)).
  - [x] `Scripts/generate_project.py` is retired (Mac #315); the checked-in project is hand-patched. It had been stale again (drops Brand.swift from the widget, reshuffles IDs), so 11.1 and 11.2 patched the Xcode project by hand.
- [x] 11.3 Mac: two-way link: applied blocks (tint, bar, calendar glyph, struck through when done); moving a block moves its event; Calendar changes read back through `CalendarLink.reconcile` as one undo with toasts; "✓ " on complete; overlap notice with Re-fit; fallback to the Taskfold calendar. Tests use an in-memory calendar (`--calendar-link-fixture`), never real calendars ([Mac #273](https://github.com/dbakp/TasskFold-MacOS/pull/273), Core mirror [iOS #289](https://github.com/dbakp/TaskFold-iOS/pull/289)).
- [x] 11.4 iOS: Schedule my day and the two-way link on iPhone (proposal sheet at a 270 pt detent, hold-and-drag ghosts, Apply with the toast's Undo, Calendar read-back with toasts, "✓ " on complete); iPad Day view shows proposals and applied blocks ([iOS #291](https://github.com/dbakp/TaskFold-iOS/pull/291)). iOS has no shake-to-undo, so Undo is the toast and bar button.
  - [x] Polish: one "Schedule my day" button plus a chevron; opaque blocks so hour lines no longer cut through them (both platforms); normal-width times inside iOS blocks (`DS.Font.blockTime` had an expanded width) ([iOS #293](https://github.com/dbakp/TaskFold-iOS/pull/293), [Mac #276](https://github.com/dbakp/TasskFold-MacOS/pull/276)).
  - [x] Schedule my day is the one way to fit the day: the "Fit my day" chip and menu item are gone, and Plan your day step 3 hands off to today's proposal on the Calendar Day view ([Mac #279](https://github.com/dbakp/TasskFold-MacOS/pull/279), [iOS #295](https://github.com/dbakp/TaskFold-iOS/pull/295)).
  - [x] The old step 3 had a toggle to also place This Evening tasks; it is back as "Also place This Evening tasks" in Schedule my day, off by default (Mac #301, iOS #317).
- [x] 11.5 Core (both): agent access (`AgentAccess.swift`): connections with pairing codes (delete stripped on create, edit and decode), scope, project, notes and shared checks, the 25-task cap, the bulk prompt over 10, 60 writes a minute, the activity log with sessions and 30-day retention, compensating undo with "Changed since", and 24-hour attribution; 27 tests ([Mac #275](https://github.com/dbakp/TasskFold-MacOS/pull/275), [iOS #292](https://github.com/dbakp/TaskFold-iOS/pull/292)).
- [x] 11.6 Mac: the `taskfold-mcp` helper (MCP over stdio, no dependencies) and a 0600 per-bundle Unix socket to the running app (it opens Taskfold hidden if needed); pairing alert with a 256-bit Keychain secret per connection; tools list_tasks, get_task, list_projects, add_tasks (Quick Add parser, 25 cap), get_day (meetings without titles) and propose_schedule (never applies); the main switch is off by default ([Mac #278](https://github.com/dbakp/TasskFold-MacOS/pull/278)). 20 protocol tests and 17 integration tests against isolated test copies.
  - [ ] Owner: one manual pairing with Claude Desktop or Claude Code on your Mac once 11.7 is in (the real alert and Keychain aren't covered by automated tests).
- [x] 11.7 Mac: Agents Settings tab (off by default), Connect sheet with the Claude Desktop, Claude Code and plain snippets (it registers the code, so an unknown code is refused without asking), update_task, complete_task and reopen_task, the Agent Activity window with Undo, Undo All and "Changed since", and a 24-hour "Claude" tag on rows and in the details header. Pairing and bulk questions are non-blocking panels with Don't Allow as the default ([Mac #280](https://github.com/dbakp/TasskFold-MacOS/pull/280)). 30 integration and 8 UI tests.
- [x] 11.8 Core (both): import mapping for Reminders, TickTick (CSV backup) and Things, a shared preview with "In X → In Taskfold" rows and warnings, and re-import keys in `source_metadata` so nothing is imported twice; 15 tests ([Mac #282](https://github.com/dbakp/TasskFold-MacOS/pull/282), [iOS #297](https://github.com/dbakp/TaskFold-iOS/pull/297)). Things repeat rules arrive as text in the notes (Things doesn't expose them).
  - [ ] Check the TickTick reader against a real TickTick backup file (the column and repeat formats were written from memory).
- [x] 11.9 Mac: one import sheet with four sources (Todoist, Things through Apple Events, TickTick backup, Reminders) under File ▸ Import… and Settings ▸ Account; preview with "Needs a look", one undo for the whole import, re-import adds nothing twice ([Mac #284](https://github.com/dbakp/TasskFold-MacOS/pull/284)). 8 UI tests on demo data; never touches real Reminders or Things.
  - [ ] Owner: a sandboxed or App Store build needs the entitlement `com.apple.security.temporary-exception.apple-events` for `com.culturedcode.ThingsMac` (not committed). The Things and Reminders readers haven't run against real data yet (Things isn't installed here).
  - [x] The preview's summary and its Import button count tasks differently (11 vs 14). Fixed: the button reads "Import 11 Tasks and 3 Subtasks", from one Core wording helper (Mac #286).
- [x] 11.10 iOS: import sheet with Reminders and TickTick; the Things card points to the Mac. (iOS #300: Settings ▸ Account ▸ Import…, Todoist inside the sheet, form sheet on iPad, 8 UI tests.)
  - [x] Polish: the iPad import sheet cut the mapping table short; it is now a full-screen cover (iOS #317).
- [x] 11.11 Core (both): live capture (`LiveCapture.swift`): segment timing, cue words, proposals. (Mac #288, iOS #302: splits on a 1.2 s pause or a cue word, reuses the Quick Add parser, 23 tests; "at nine" reads as 9:00, "next week" is not a cue.)
- [x] 11.12 Mac, then iOS: the live voice sheet (one PR each).
  - [x] Mac (#290): the Quick Add microphone on an empty field opens the listening sheet; cards form live, tidy-up with Undo, Add as one undo; 7 UI tests from a scripted transcript. "Keep talking" after stop is cut (capture can't resume). The real microphone path compiles but is untested; check it by hand.
  - [x] Fix (#291): #290 regenerated the project with the stale generator, which dropped two files from the widgets and broke the Release build of main. Restored; agents now hand-patch the project file only.
  - [x] iOS: the same sheet as a large-detent sheet on iPhone and a form sheet on iPad; the microphone in Quick Add (empty title opens it, with text keeps dictation) and a hold on the iPhone "+" (about 0.65 s, without moving) open it (iOS #305). 9 UI tests from a scripted transcript. The real microphone path compiles but is untested; check it by hand on a device.
- [x] 11.13 Both: day at a glance (`Briefing.swift`) and the Today cards.
  - [x] Core (Mac #294, iOS #307): `Briefing.swift`, the drop rule and "Not today", 37 tests. The morning card hides at 12:00 or the working-hours midpoint, whichever is later (spec rule kept over the 12:30 example).
  - [x] Mac (#295): morning and wrap-up cards under the Today ring, buttons reuse Schedule my day, Plan your day, Someday and Shutdown; 12 UI tests.
  - [x] Fix (Mac #297, iOS #309): the card now takes its figures from the Today ring, with a test that both agree in every state.
  - [x] iOS (#310): the same cards on iPhone and iPad, replacing the planning chip while shown; 12 UI tests on each device.
- [x] 11.14 iOS: Siri snippets and the focus-session Live Activity (replaces the dismiss-only stub).
  - [x] iOS #312 (Core mirror Mac #299): focus Live Activity on the Lock Screen and Dynamic Island with Pause/Resume, +5 min and Done; Siri cards for Add task (with Undo) and What's left today (tick to complete). Core suites pass in both repos.
  - [ ] On a real iPhone (owner): lock the phone during a focus session and check the Lock Screen and Dynamic Island, including that the compact island shows a ring (the in-app capture draws a spinner); ask Siri "What's left today".
  - [ ] iPhone Duo: open and half-open posture check (needs simulator access); the default posture looks right and full screen is not forced.
  - Note: on iOS 18 to 25 the spoken Add and Due Today phrases are gone (App Shortcuts cap of 10); the actions stay in Shortcuts. Kept as is, since iOS 26 is current.
- [x] 11.15 Both: craft: ring close, the fold, empty Today, the two-note sound.
  - [x] Mac #301 (Core mirror iOS #314, `CraftMoments.swift`, 13 tests): the last planned task closes the ring once a day (600 ms sweep to a crimson ring with a check, a 0.2 s fade with Reduce Motion), "Day done · 4h planned, 4h done" and the Tomorrow line; the two-note `complete-ring.wav` only when the completion sound is on; completed rows fold up along their top edge (the earlier crease-and-fly fold stays for Today rows with a ring segment); empty Today reads "A clear day." with Open Inbox and Pick from Someday only when those hold tasks. A string-typed sound preference no longer reads as on. 7 new UI tests.
  - [x] Mac fix (#303): on an empty Today the header shows only the title and date above "A clear day." (the ring returns while a drag is active, as the drop target); 2 UI tests.
  - [x] Mac UI tests `testDayRingPlanTrayPlansAndUndoes` and `testRowClickThenSpaceCompletesAfterSidebarFocus` fixed (Mac #309). The morning briefing card refused to shrink, so Today grew taller than the window and the Undo toast and sidebar footer fell below it; the row test also expected the old "Today" label. The Mac scheme now uses a test plan with `systemAttachmentLifetime = keepNever`.
  - [x] Mac: 13 other UI tests failed on unchanged main. 10 fixed in Mac #311: nine were out of date (a click now selects and double-click opens details since #242, the new Quick Add placeholder since #254, Finder result order, a menu match that hit the menu bar), and one was a real bug: Quick Add opened from the New Task button had no keyboard focus. `testPinnedNoteReadEditUnpinUndoAndRelaunch` could not be made to fail again.
  - [x] Mac: the three reminder-route UI tests hung in a layout loop, fixed in Mac #313. Opening a task from outside the app (a reminder notification, widget, Spotlight, the menu bar) could switch section while the details popover was anchored inside the shared task table; the next list took the table over mid-update, which closed the popover inside SwiftUI's update and looped. Real users could hit it. The popover now closes before the section changes, and an open that changes section anchors it at the top of the window. All 108 runnable Mac UI tests pass.
  - [x] Mac: `generate_project.py` is retired (Mac #315). Isolated UI runs, `test_mac.sh` and `make_dmg.sh` use the checked-in project, trimmed by `Scripts/project_variants.py`, so they keep the test plan. `systemAttachmentLifetime = keepNever` alone still kept a screen recording of failed runs; adding `uiTestingScreenshotsLifetime = keepNever` keeps none (checked from attachment metadata only). All 108 runnable Mac UI tests pass with it.
  - [x] iOS: the minimum OS is now iOS/iPadOS 17.0 so the owner's iPad Pro 10.5" (2017, capped at iPadOS 17.7) can run it (iOS #327, Core guards Mac #317). iOS 18 and later keep their code paths unchanged. On 17: no Control Center controls; App Shortcuts only from 17.4, without Open Project / Show List / Open Task; older tab bars (iPad keeps the sidebar as the switcher); default sheet sizes; Quick Add completions only at the end of the text and a plain underline; a plain note editor; no hero title fade; calendar hold-to-drag via long press.
  - [ ] Check the iPadOS 17 fallbacks on the real iPad Pro (no iOS 17 simulator runtime is installed, so they have only been compiled).
  - [x] Calendar titles and period headings in Fraunces; SF Expanded removed everywhere (day figures, Today ring, ring figures) in both apps (iOS #329, Mac #319).
  - [x] iPad sidebar: the selected row's fill sits 10 pt from the sidebar edges with its icon and badge 12 pt inside; Projects and Labels headers line up with the rows and collapse/expand with a test (iOS #330). Owner checked it on the iPad mini (iPadOS 18).
  - [x] iPad speed: section switches and task opens no longer re-run every kept task list (environment actions compare equal; rings memoised). Measured on the iPad Pro 10.5" with 2000 tasks: switch 2.0–3.4 s → 0.8–1.3 s, first task open ~2.7 s → 1.0–2.0 s (iOS #331).
  - [x] iPad popover: a tap outside a task's popover, or the popover for several selected tasks, only closes it; the tapped row or button no longer acts (iOS #333).
  - [x] iPad speed, round 2: kept section screens and the five sidebars skip re-evaluation on a switch. iPad Pro 10.5", 2000 tasks: warm switch 1.23 s → 0.81 s, first visit to a pushed project 3.6 s → 2.0 s, Browse 1.0 s → 0.76 s, Calendar 1.35 s → 1.07 s (iOS #334).
  - [x] iPad speed, round 3: a task list re-evaluates on width only when the detail pane's fit changes. First visit to Upcoming 3.3 s → 3.0 s, other gains kept (iOS #336).
  - [x] Drag a task between a project's sections in list view on iPhone and iPad (rows, empty sections, no section); the long-press menu stays. The Mac already did this and now has a UI test (iOS #338, Mac #323).
  - [x] iPad: drag the New Task button (the iPad's "+") into a list, a day or a project section, as on the phone; a quick tap still opens Quick Add. All 20 + drag UI tests pass on iPad and iPhone (iOS #340).
  - [x] Sync: a change the server refuses no longer stops the app from reading. It is parked with a notice and retried on the next manual sync. Deleting a project now moves parent tasks before their subtasks, which the server needs. This was why a Todoist import looked empty on the Mac (no projects, no dates): a queued project deletion was refused and blocked every read (iOS #344, Mac #328).
  - [x] iPad: dragging the New Task button (+) onto a day in Upcoming no longer stutters. Highlighting the day under the finger re-rendered and regrouped the whole Upcoming list each time the finger crossed a day; now only that day's highlight updates. iPad simulator, 2004 tasks: longest frame 252 ms → 16.7 ms, list re-renders per drag 5 → 0. A timing UI test guards it; all 25 + drag and day drag tests pass on iPad and iPhone (iOS #349).
  - [x] iPad: opening a project, filter or label from the sidebar no longer flashes another screen first. The Browse tab showed its previous screen, then its first screen, then the destination; now it is rebuilt straight onto the destination, and the Browse row pops old screens out of sight before showing. A frame-by-frame UI test covers 28 switches; switch timing did not regress (iOS #353). One empty frame remains when picking the Browse row while a project is open.
  - [x] iPad speed: the first visit to Upcoming was slower after #334. The cause was a conditional body in the section root. Fixed in iOS #355: settle 1158 ms against 1874 ms on old main and about 1430 ms before #334 (iPad A16 simulator, 2000 tasks, Debug). Not yet checked on a real iPad. Pre-existing failure, also on old main: testPadSidebarOpensFilterAndLabelLandscape.
  - [ ] iPad speed: the first task open costs about 1.1 s against 0.7 s later (Debug, simulator). The extra 370 ms is the Swift runtime's one-time protocol-conformance lookup during popover sizing, which is a Debug-build cost. Release showed no first-open penalty, but its fixture may not have loaded. No change made: a warm-up would need a scratch store. Check on a real iPad with a Release build before doing more.
  - [x] iPad: tapping the Browse row while a project, filter or label is open no longer shows an empty frame; Browse's first screen is there from the first frame (iOS #357). The old screen can still share the window with it for about 6 frames; not yet checked by eye.
  - [x] Tests: the iPad first-frame section-switch test runs in about 58 s instead of 345 s with the same checks (iOS #358). The iPad landscape sidebar test no longer taps a row hidden under the status bar; all 15 non-perf iPad navigation tests pass (iOS #359).
  - [x] Mac: the sidebar profile row is one accessible control with a spoken name (it was two unlabelled buttons), and its UI test passes (Mac #338). The Agents UI tests no longer crash the test runner when taking a screenshot; all 8 pass (Mac #339). Full Mac run: 155 passed, 166 skipped, 3 failed before #339; 4292 unit tests pass. The two Mac tests listed as failing earlier pass now.
  - [x] iPad board: the reported scroll jump after completing a task was the UI test, not the app. The test tapped a Complete button that was off screen, so XCUITest scrolled the board to reach it. The test now brings the column into view first and passes on iPad and iPhone (iOS #361).
  - [x] Tests: the other Mac UI test files that take screenshots (ChildRows, Import, TaskfoldMacUITests) don't crash the test runner; one test per file was run in a fresh runner, and none crashed. The AudioComment screenshot test was skipped in that run, so it hasn't been run.
  - [x] Profile section design pass: one row with a 30 pt round avatar (hairline, cropped), name and email (middle truncation), the account menu and "…" on one line, and initials on a tinted circle when there's no photo or it fails to load. The Mac bug was a borderless Menu that drew the Google photo unclipped at full size. iPhone and iPad Settings and the toolbar avatar use the same avatar. Off-screen renders checked in light, dark, long text and narrow widths (Mac #334, iOS #351). Not run: the Mac UI test (the test runner couldn't launch the app here); a real Google photo over the network.
  - [x] Boards (Upcoming, Today, labels, projects): holding a dragged card near the left or right edge scrolls the board, faster nearer the edge, so a task can be dropped on a day that isn't visible. UI tests pass on Mac, iPhone and iPad (Mac #331, iOS #347). Already failing before this change and still open: Mac `testOverdueReorderAndReschedule` and `testProjectCollapseBoardCreationAndMove` (off-screen rows), iPad `testProjectQuickAssignmentAndBoardCompletion` (header position after completing).
  - [x] iOS #317: the same craft moments on iPhone and iPad (ring close with a success haptic, top-edge fold, "A clear day." with no header ring), the This Evening toggle in the Schedule my day sheet, and the iPad import screen as a full-screen cover so the whole mapping table shows. 9 new UI tests; Craft, Import, Briefing, iPad navigation and Schedule my day suites pass on iPhone and iPad.
  - [x] The ring now closes however the last planned task is completed: the task editor, Calendar, bulk select, keyboard, Plan your day, habits, and widgets, Siri or agents while the app is open (Mac #306, iOS #319; `CraftMoments.ringClose`, 16 tests). It is derived from the day's state, still once a day, and never plays on opening an already finished day; a completion made away from Today plays the cue then and shows the closed ring when Today appears. UI tests cover the editor (Mac), Calendar, bulk select and relaunch.
  - [x] iOS: the task editor's checkbox only took taps on its thin ring, so tapping its centre did nothing. Fixed by making the whole checkbox tappable, with a UI test that completing from the editor closes the ring (iOS #321).
  - [x] Calendar Day view: dropping or resizing a block keeps the hours exactly where they were; each drop used to scroll the hour before the block's new start to the top. The scheduling sheet, Schedule my day and the first scroll to the working day still scroll. UI tests on iPhone, iPad and Mac fail before and pass after (iOS #364, Mac #343). The iPad week grid didn't have the bug. The Day and week grids have no edge scroll while a block is held; that would be a new feature.
  - [x] Settings no longer jumps between sections. Mac: one fixed window size for every tab (the window used to resize per tab, 339–819 pt); taller tabs scroll inside it (Mac #344). iPhone and iPad: every section uses the same centred column and inline title, and Places opens with its list instead of a spinner (iOS #365). Layout UI tests fail before and pass after. Already failing on iPad mini before this change: testSettingsPagesKeepControlsAccessible, testPlacesScreensAtLargestTextFitTheScreen.
  - [x] Mac: one click on a task opens its details popover (on release); a press that becomes a drag never opens it and closes an open one. Modifier clicks only select; the row's own controls keep their clicks; the keyboard stays with the list (arrows move, the popover follows, Esc closes). Lists, board cards and Someday (Mac #345). Not checked by eye: a click on another row while the popover is open slides it or briefly refades it. Already failing before: testBulkDeadline… and testInboxReorderAndOverdueCollapse.
  - [x] iPad: the portrait sidebar opens over the content instead of tiling first and jumping; switching to Browse no longer shows Browse's previous screen for about 170 ms; the section being left closes its sidebar. Frame-checked UI tests in both orientations (32 portrait switches) fail without the fix; Release recording shows single-frame switches (iOS #366). Not yet checked on a real iPad or iPadOS 17/18.
  - [x] Cleanup: removed the old finalflow and signinpreview test apps from the UITestShard2 simulator. The leftover Mac folder com.dbakp.taskfold.mac.profiledesign is protected by macOS; the owner moves it to the Trash in Finder.
  - [x] Hosting: Supabase moved from Pro to the Free plan on 9 December 2026 (TaskFold and Uniora active, Releasable paused). Usage then: database 47 MB of 500 MB, storage 70 KB of 1 GB, 2 monthly active users.

  - [x] Design review (phase 12), approved by the owner on 10 December 2026. Boards: the title lines up with the first column (Mac); the Today board gets its title (iPhone, iPad); cards show the project only on Upcoming; dark cards sit lighter than their column; one plain section count everywhere; card details flow on one line (Mac); board header dates read "9 Dec" (shared Core). Upcoming list: an always-visible "+" on every day header adds a task to that day; the "New task" row stays only on empty days; Mac ⌘N uses the selected task's day. Today: one Shut Down while the wrap-up card shows (Mac). Task details: empty Blocked by and Attachments sit behind "+ More" (iPhone, iPad; the Mac already did this). iPhone Inbox: no hairline above the first row. Radii and spacing from tokens (Mac #348, #347; iOS #368). New UI tests pass on Mac, iPhone and iPad. Not yet done: a full-suite run; a real-device check.
**Decisions (the owner approved every default in bold on 3 December 2026)**
1. Where Agents live in Settings: **a sixth tab, "Agents"**, or a section inside Privacy.
2. Default permissions for a new agent: **Read and Add on; Change and Complete opt-in; Delete never offered.**
3. A hosted connector for ChatGPT and claude.ai on the web: **not in Phase 11**; later, after hosted-service sign-off.
4. "Added by" attribution: **Mac only at first**, synced later.
5. Linked calendar events are named: **the task title** (a "Busy" option later).
6. A completed task's event: **kept, prefixed "✓ "**, or removed.
7. iOS Live Activity (from step E): **rebuild it for focus sessions only.**
8. Things import needs an Apple Events exception: **build it**; ship it in the direct, notarised build if the Mac App Store rejects it.
9. The fold completion animation: **yes** (Reduce Motion keeps the fade).
10. A morning briefing notification: **off**; the card only.
11. Build order: **11.1 to 11.15 as listed.**

**Risks:** agents send what they read to their own cloud (said plainly in Settings; notes and shared projects off by default); prompt injection through shared task text (shared projects excluded by default); the agent helper and Things import may only be allowed outside the Mac App Store; task titles appearing in shared work calendars (decision 5); EventKit echo loops between devices (last-written comparison in Core). Owner-blocked and outside these steps: the notarised Mac build and TestFlight (paid Apple Developer Program, Phase 5), which is also the likely channel for Agents and Things import; server push reminders (step E). Nothing Apple-signed (Siri, Live Activity on a device) can be proven until that program is paid for.

### Mac first run (design review mac-r2, 19 November 2026)
- [x] **PR 1, first-run fixes** ([Mac #199](https://github.com/dbakp/TasskFold-MacOS/pull/199), [iOS #211](https://github.com/dbakp/TaskFold-iOS/pull/211)):
  - [x] CAL-1 and CAL-2: the setup banner sits in the detail column, can be closed and says "Widgets can’t see your tasks yet. Your tasks are safe." Debug builds without an App Group hide it.
  - [x] OA-1: fixtures and previews no longer save local mode, the accent, `onboardingSeen` or `mac.view.*`. A one-off repair clears a leaked local-mode flag when the local workspace holds only starter or preview rows (Core `startLocal(persist:)`, `LocalModeDefaults`).
  - [x] O-1: `Scripts/capture.sh` uses an isolated bundle, `open -n` and its own PID, with no `pkill` and the banner left on.
  - [x] CAL-3, CAL-4, CAL-5 and CAL-7:
    - Today is always enabled.
    - The Year view has day numbers, workload dots and a today circle.
    - Week columns are at least 144 pt and scroll sideways, and the view switcher becomes a pull-down in narrow windows.
    - The period subtitles show the exact dates.
  - [x] L-1: click a row, then press Space to complete it.
  - [x] IQ-1: Add ▸ Subtask, Comment, Waiting on and Blocker focus their own field.
- [x] **PR 2, sign-in screen and account entry points** (OA-2 to OA-10, OA-12, OA-13, S-6, O-2; Mac and iOS):
  - [x] Two-pane Mac sign-in (Fraunces headings, no watermark) and a compact "Sign in to sync" sheet; iOS gets the equivalent screen and sheet.
  - [x] Create account with a live password rule, Forgot password by 6-digit code (Core `Backend.verifyRecovery`), plain-word errors, separate Google and email spinners.
  - [x] Google is gated on `Backend.authProviders()` (cached 24 hours; offline leaves it enabled).
  - [x] Local mode: "Not synced / Sign in" card (Mac sidebar, iOS Browse and Settings), ⌘⇧L, "Close Local Workspace" instead of the red "Leave", and an offer to bring local tasks into the account (`LocalWorkspaceTransfer`).
  - [x] The always-on "Synced" label is gone. A dot on the account button appears only for a sync problem, explained in its menu or Settings (`SyncIssue`, `NWPathMonitor`, no polling).
  - [x] Hosted auth uses 6-digit codes and the recovery template includes `{{ .Token }}`; Google is enabled in hosted Supabase (20 November).
- [x] **PR 3, starter-project onboarding** (branch `starter-onboarding` in both repos; OA-11, OA-14 and the onboarding redesign):
  - [x] After the first sign-in (or choosing local mode): a skippable "Set up your day" sheet (working hours and where the app opens), then one welcome card with "Show me", replacing the five-page tour.
  - [x] The starter project "Get to know Taskfold" (the app's Blue) has six real tasks that tick themselves off: add a task with a date or priority in Quick Add, drag the dated task to tomorrow, add a subtask, set working hours, connect a calendar, and open the account on the other platform. A progress card, a sidebar or Browse pill and an Undo toast show it; Help ▸ Show Starter Project (Mac) and Settings ▸ Show Starter Project (iPhone) bring it back.
  - [x] Works for signed-in accounts as well as local mode. IDs are UUIDv5 of the account, "starter-v1" and a key, so two devices write the same rows. The "seeded" flag lives in the account's existing `profiles.preferences` JSON (`onboarding.starter`), with no hosted migration; local mode keeps it in the local profile row. An account that already has work is never given a starter project.
  - Core: new `Onboarding.swift` (pure rules, tested) and `OnboardingStore.swift` (applies them to the Store); `Store.seedGettingStarted` is gone.
  - Not done: the Holidays row of the mockup (no holiday setting exists to save it to), and carrying starter progress from local mode into an account (the starter project is left out of the PR 2 migration).
- [x] **PR 4, polish** ([Mac #210](https://github.com/dbakp/TasskFold-MacOS/pull/210)).

## Phase 0 outcome (10 November 2026)
- **Baseline.**
  - Mac: Core tests 4,376 run, 0 failed, 46 skipped; Debug build succeeds in about 2 minutes.
  - iOS: Core tests 4,354 run with **2 failures** in `WatchFreshnessTests`. They look date or time-zone dependent, so the fix goes in Phase 1. The Debug simulator build succeeds in about 3 minutes.
- **Visual checks are blocked on this Mac.**
  - No iOS Simulator runtime is installed.
  - Screen Recording permission hasn't been granted to the terminal, so Mac screenshots fail.
- **CI deferred.** GitHub's newest macOS runner has Xcode 26.6 (Swift 6.3). The code needs the Swift 6.4 SDK used locally. Merges are gated on local checks until runners catch up.
- **Gated features found.** All are off by default; Info.plist keys are absent.
  - Teams/organization, plus native team moves and edits
  - Audio comment drafts, publishing and restoration
  - Subtask record reads, writes and completion batches, including mixed completion
  - Email capture
  - Webhooks and automation keys (Mac)
  - Server reminders
  - Geofence delivery
  - Distribution
  - Provider OAuth
  - Safe upgrades for older app versions
  - These feed the Phase 3 ship, hide or cut decision.

### Phase 5: deferred to the end (your decision, 10 November 2026)
- **Distribution.** A notarised Mac build with widgets, and TestFlight for iOS. Your Apple Developer account is the free tier, so only local development builds are possible until then.
- **Two-way Google and Outlook calendar sync.** Waiting on OAuth client IDs.

## 4. Decisions needed from you
1. **Process reset:** may I slim the `AGENTS.md` rules and stop the evidence and `px-progress` ritual?
2. **Apple Developer Program:** free account; distribution deferred to Phase 5 (decided 10 November 2026).
3. **CI:** add GitHub Actions (uses macOS runner minutes), or merge after local checks only?
4. **Start point:** Phase 0, then Phase 1 in order?
5. **Security before launch (security review, 13 November 2026):**
   - Turn on email confirmation with your own SMTP. Auto-confirm lets someone sign up with another person's address and accept invitations sent to it.
   - `send-invitation-email` now has source in the repo (Lettermint, with server-side claims; migration `20261120100000` applied) but the hosted copy is still the old one until `LETTERMINT_API_TOKEN` is set and it is redeployed. `send-invitation-response-email` still has no source: delete it or bring it in (your call).
   - ~~Drop the public listing policy on profile pictures.~~ Done (server hardening, confirmed 21 November).
   - Confirm the due-task check secret is at least 32 characters.
   - ~~Deploy the server hardening~~ Deployed 13–14 November; rotating `CRON_SECRET` to 32+ characters is still yours.
   - Optional: scrub your email, user ID and raw build logs from the public Mac repo (needs a history rewrite).
