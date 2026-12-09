# Sign-off: T86 command contract and verb table
**Feature:** T86 command contract and verb table (#86)
**Readiness:** Unverified

| Id | Scenario | Mode | User-facing | QA | User | Note |
|---|---|---|---|---|---|---|
| S1 | Declare a command with `use Alchemy.Command, name: :look, verbs: ["look", "l"], syntax: "[target]"` and a `run/2` callback, collect it through `Alchemy.Command.registrations/2`, then load the manifest. Expected: `:commands` contains key `{owner, :look}` and metadata includes the declared verbs and syntax. Verify `l` is accepted as declared while an undeclared abbreviation such as `lo` does not match. | automated | n | Pass |  |  |
| S2 | Configure two commands with different names that both claim `look`, with no command or runtime override. Start the application through its normal plugin startup path. Expected: startup returns/fails with `{:verb_conflict, "look", claimants}` naming both command registrations, and the listener supervisor has not opened a listener. | automated | n | Pass |  |  |
| S3 | Repeat S2 with the plugin manifests presented in reversed order. Expected: the same conflict is reported and neither manifest order selects a winner. Separately declare B's `overrides: {owner_a, :look}` without B's manifest requiring owner A. Expected: startup still reports a conflict. | automated | n | Pass |  |  |
| S4 | Configure B with `overrides: {owner_a, :look}` and B's manifest with `requires: [owner_a]`; both commands claim `look`. Expected: startup succeeds and the verb table resolves `look` to B. | automated | n | Pass |  |  |
| S5 | Configure two claimants and set runtime `command_overrides` to map `"look"` to the registration key of one claimant. Expected: startup succeeds and the verb table assigns `look` to that claimant. | automated | n | Pass |  |  |
| S6 | Load two registrations whose keys are the same `{owner, name}`. Expected: startup fails through the existing duplicate registration path with duplicate `{type, key}` details naming both owners and the key; the verb override mechanism does not mask the duplicate. | automated | n | Pass |  |  |
| S7 | Conditional on open decision 2 accepting variants in v1: configure two commands claiming `look` with `variant: true`. Expected: startup succeeds and the verb table retains both commands in plugin dependency order. If the owner rejects variants, this scenario and AC6 are withdrawn and a shared-verb startup conflict is expected instead. | automated | n | Pass |  |  |
