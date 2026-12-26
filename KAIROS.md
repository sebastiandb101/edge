# KAIROS

KAIROS is an independent, local-first development fork of [OpenStrap Edge](https://github.com/OpenStrap/edge) (AGPL-3.0). No affiliation with WHOOP or Apple. Upstream data formats and credits are retained.

## 0.16.0 (89)

KAIROS presents sleep, recovery and load side by side, a local briefing, physiological comparisons, training and 7/30/90-day trends. Coach and profile open as routes. Missing observations remain gaps. Daily stress history is not an hourly recording. Render tests use fixtures, never the user's records.

The Watch target adds HealthKit workout recording for outdoor running and strength. Route collection is opt-in and requires location and Health permissions. A saved Health workout does not guarantee import into the phone database. Both the signature and actual hardware behavior require device validation. The iPhone-only package omits the Watch target.

Keep the original installation and its backup until history has been verified in KAIROS. Separate application containers do not imply automatic data transfer. Verify dates and sample counts before drawing conclusions from empty states.

## 0.15.0 (88) — new KAIROS front end

The signed-in shell mounts four **new** KAIROS pages, with their own typography, layout, components, navigation, charts, and read states. They do not embed HomeScreen, SleepTab, WorkoutScreen or HealthScreen at the four roots. These upstream screens are retained as secondary detail/tool destinations until their individual editors and charts are replaced. The workout engine, sensor parsing, storage, recalculation, backup/import and authorization flows remain in use instead of being reimplemented by guessing the protocol.

- Today: dominant recovery gauge; separate sleep and strain measures, actual resting heart rate, RMSSD, steps, active energy, dated history and compact band state. No score becomes zero. Provisional data is marked.
- Rest: recorded total and efficiency, actual stage timeline and stage totals, preceding recorded nights.
- Training: load, steps, active energy, the real activity picker and workout host, manual activity entry, nutrition, recent sessions and full history.
- Health: dated resting heart rate, RMSSD, respiration, estimated stress, and 14-calendar-day charts with genuine missing days, plus further readings/report export.
- The local-session app shell uses its own monochrome navigation, keeping the existing deep-links and running-workout banner.
- Import is directly reachable. The original OpenStrap installation keeps its own data sandbox; a KAIROS install does not acquire that database by merely connecting to the same band. Keep both apps; export a complete encrypted backup from the installation that has the data and use KAIROS's existing database importer. Do not import settings or secrets into a public service. Import compatibility and actual results need physical-device validation; the importer reports partial merges and recomputation failures.
- Diagnostic consent defaults off if no choice was explicitly saved. Explicit existing user preferences are preserved.
- The selected monogram, bundle identifiers and existing local database schema are unchanged. Apple build compilation is gated on tests covering each primary page with and without data, Spanish text scaling and actual navigation.

This is an intermediate development release. Independent Apple Watch workouts, new nutrition capture, Apple Health and Strava end-to-end integration, coach behavior and remaining secondary screens are **not independently verified or completed by this change**. The previews are strictly synthetic, generated from the deployed Flutter page classes in CI.

See the upstream licensing files. Never commit personal health records, account tokens or certificates.
