# Factory settings JSON contract

This document defines the output of `bin/settings.sh`, the command the dashboard plugin uses to read and change the four allowed settings in `~/.orca/software-factory/intake-policy.json`.

## What the command is and what it is not

`bin/settings.sh` implements version 1 of this contract.

The command changes only the four settings in the table below.
It never changes `merge.requires`, `merge.mode`, labels, models, paths, the `dashboard.actions` switches or `repositories.<project>.allowBotMergeLocked`, and it cannot remove a repository key.
Each change is validated by the installed `bin/validate-policy.sh` before it replaces the policy.
Every other key keeps its value and the policy file permissions stay the same.

| Setting | Scope | Allowed |
| -- | -- | -- |
| `limits.maxConcurrentImplementations` | Whole factory | 1 to 20 |
| `limits.maxRemediationAttempts` | Whole factory | 1 to 5 |
| `allowBotMerge` | One repository | `true` or `false` |
| `prScreenshots` | One repository | `off`, `ui-only` or `always` |

A repository is named by its slug, derived the same way as `repo_slug` in `bin/status.sh`.

## Commands

- `bin/settings.sh show --json`
- `bin/settings.sh set --json --key KEY [--repo SLUG] --old VALUE --new VALUE`

`--json` is required.
Without it the command prints its usage to stderr and exits 2.
`--repo` is required for `allowBotMerge` and `prScreenshots` and refused for the two limits.
For a missing repository key, `--old` accepts the word `unset`.
`set` always writes the explicit repository key and never changes the global one.

## `show` output

`show` exits 0 even while `dashboard.actions.settings` is off, with `actionsEnabled` false and every row `editable` false.
Only the JSON value `true` counts as on.

```json
{
  "schemaVersion": 1,
  "ok": true,
  "actionsEnabled": false,
  "settings": [
    {
      "key": "limits.maxConcurrentImplementations",
      "repository": null,
      "type": "integer",
      "min": 1,
      "max": 20,
      "value": 20,
      "effective": 20,
      "source": "policy",
      "editable": false,
      "notEditableReason": "switch-off",
      "moreFreedomWhen": "increase"
    },
    {
      "key": "allowBotMerge",
      "repository": {"slug": "openchamber", "name": "OpenChamber"},
      "type": "boolean",
      "options": [false],
      "value": false,
      "effective": false,
      "source": "policy",
      "locked": true,
      "editable": false,
      "notEditableReason": "locked",
      "moreFreedomWhen": true
    }
  ]
}
```

The `settings` array has one row for each of the two limits, then one `allowBotMerge` row and one `prScreenshots` row per repository.

- `value` is what is stored at that exact place, or `null` when the key is missing.
- `effective` is what the factory uses.
- `source` is `repository`, `policy` or `default`.
- `locked` appears only on `allowBotMerge` rows; other settings of a locked repository stay editable.
- `notEditableReason` is `null`, `switch-off`, `locked` or `missing`.
  `locked` wins over `switch-off`, because turning the switch on would not help.
  `missing` marks a factory limit row whose stored value is missing or is not a whole number of 0 or more, or a repository row whose stored value is present but is not one of its allowed values, so `--old` can never match it and `set` would refuse; it also wins over `switch-off`, except that `locked` still wins on an `allowBotMerge` row.
- `moreFreedomWhen` is `increase` for the two limits, `true` for `allowBotMerge` and `null` for `prScreenshots`.
- For an `allowBotMerge` row, `true` is left out of `options` unless global `merge.allowBotMerge` is true and the merge mode that applies to that repository is `onApproval`.

## `set` success output

```json
{
  "schemaVersion": 1,
  "ok": true,
  "changed": true,
  "key": "limits.maxConcurrentImplementations",
  "repository": null,
  "old": 20,
  "new": 10,
  "effective": 10,
  "moreFreedom": false,
  "notes": ["running-work-continues"]
}
```

`moreFreedom` is true for `allowBotMerge` from false to true and for raising either limit compared with the old effective number.
It is false for lowering a limit, for `prScreenshots`, for a missing `allowBotMerge` going to true and for a no-op.
It is information for the plugin, which can ask for a second press; `set` demands no extra argument.
`notes` carries `running-work-continues` when either limit is lowered, because lowering a limit stops no running work.
When the new value is already stored, `changed` is false and there is no backup and no write.

## Refusal and failure output

```json
{
  "schemaVersion": 1,
  "ok": false,
  "changed": false,
  "code": "value-changed",
  "message": "The setting has changed since it was read.",
  "key": "limits.maxConcurrentImplementations",
  "repository": null,
  "current": 15,
  "effective": 15
}
```

With `--json`, every exit prints exactly one JSON object on stdout.
Free text goes to stderr, and no full path appears in the output.
Unknown fields may be ignored by the reader, as in `docs/STATUS-JSON.md`.

`set` checks in this order: arguments, readable policy, repository slug, the `settings` lock and the `install` lock, then under the lock the switch, the repository lock, the owner merge condition and the old value.
A failed step leaves the old policy byte for byte unchanged and leaves no temporary file.

## Exit codes and codes

| Exit | Meaning | Codes |
| -- | -- | -- |
| 0 | Done, or the new value was already stored | none |
| 1 | Refused | `switch-off`, `locked`, `approval-not-required`, `value-changed` |
| 2 | Wrong input | `bad-arguments`, `unknown-key`, `unknown-repository`, `bad-value` |
| 3 | Could not finish, old file untouched | `busy`, `policy-unreadable`, `policy-check-failed`, `write-failed` |

- `switch-off`: `dashboard.actions.settings` is not the JSON value `true`.
- `locked`: `repositories.<project>.allowBotMergeLocked` is present and not false.
- `approval-not-required`: `allowBotMerge` cannot be turned on unless global `merge.allowBotMerge` is true and the applicable merge mode is `onApproval`; switching it off stays allowed when other rules allow it.
- `value-changed`: `--old` does not match the stored value; `current` and `effective` are reported.
- `busy`: the `settings` lock is held or an install is running.
- `policy-check-failed`: the policy check is missing, not executable or reported a FAIL on the new file.
