# Fire-time entry point for OS-native scheduled sends

Reads the serialized args, sends through `fire_scheduled()` and cleans
up. The args file's extension says how far the send has come, for
[`mc_scheduled()`](https://newgraphenvironment.github.io/mc/reference/mc_scheduled.md):
`.json` until its time, `.sending` from then on, and `.failed` or
`.skipped` when the mail did not go. It is removed once the mail has
gone.
[`mc_unschedule()`](https://newgraphenvironment.github.io/mc/reference/mc_unschedule.md)
renames the same file, so only one of the two gets it, and a send that
finds it gone stops there.

## Usage

``` r
run_scheduled_send(args_json_path)
```

## Arguments

- args_json_path:

  Path to the JSON file written by the backend at schedule time (e.g.
  `~/.mc/scheduled/<uuid>.json`).

## Value

Invisibly `NULL`. Side effects: log entries,
[`mc_send()`](https://newgraphenvironment.github.io/mc/reference/mc_send.md)
call, cleanup of scheduling artifacts. Errors when the send failed, and
not when it came too late or was cancelled.
