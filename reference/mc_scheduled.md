# List scheduled sends that have not gone out

Reads the sends that
[`mc_send()`](https://newgraphenvironment.github.io/mc/reference/mc_send.md)
scheduled with the operating system (`launchd` on macOS, `at` on Linux)
and that are still in `~/.mc/scheduled`: those waiting for their time,
and those whose time passed without a send.

## Usage

``` r
mc_scheduled()
```

## Value

A data frame, soonest first, with one row for each send:

- `id`:

  Its name, for
  [`mc_unschedule()`](https://newgraphenvironment.github.io/mc/reference/mc_unschedule.md).

- `send_at`:

  When it is due.

- `to`, `subject`:

  Who it goes to and its subject. `to` is the sender for a copy to self.

- `status`:

  `"waiting"`, or `"sending"` while it goes. Any other did not go out,
  or may not have, and does not go by itself: `"failed"`; `"skipped"`,
  when its job ran too late; `"overdue"`, when its time passed and its
  job never began to send; `"unfinished"`, when its job started to send
  and stopped without a result, so look in Gmail's Sent; and
  `"unreadable"`, when its file cannot be read. `~/.mc/send_log.txt` has
  the reason. It stays listed until
  [`mc_unschedule()`](https://newgraphenvironment.github.io/mc/reference/mc_unschedule.md)
  removes it.

## Details

A send scheduled with `scheduler = "callr"` lives in an R process and is
not listed; cancel it with the `$kill()` of the handle
[`mc_send()`](https://newgraphenvironment.github.io/mc/reference/mc_send.md)
returned.

## See also

[`mc_unschedule()`](https://newgraphenvironment.github.io/mc/reference/mc_unschedule.md)
to cancel one,
[`mc_send()`](https://newgraphenvironment.github.io/mc/reference/mc_send.md)
to schedule one.

## Examples

``` r
mc_scheduled()
#> [1] id      send_at to      subject status 
#> <0 rows> (or 0-length row.names)
```
