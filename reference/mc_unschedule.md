# Cancel a scheduled send

Removes a send that
[`mc_scheduled()`](https://newgraphenvironment.github.io/mc/reference/mc_scheduled.md)
lists, so it does not go out: its job, and its file in
`~/.mc/scheduled`. Also clears away one that did not go.

## Usage

``` r
mc_unschedule(id)
```

## Arguments

- id:

  The send's `id`, from
  [`mc_scheduled()`](https://newgraphenvironment.github.io/mc/reference/mc_scheduled.md).

## Value

`id`, invisibly. Errors when there is no such send, and when it is being
sent at this moment.

## See also

[`mc_scheduled()`](https://newgraphenvironment.github.io/mc/reference/mc_scheduled.md)
to list them.

## Examples

``` r
if (FALSE) { # \dontrun{
waiting <- mc_scheduled()
mc_unschedule(waiting$id[1])
} # }
# An id that is not in the list is an error
try(mc_unschedule("20260101090000-abcd1234"))
#> Error : No scheduled send `20260101090000-abcd1234`. mc_scheduled() lists them.
```
