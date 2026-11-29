# Suite time limits

`check_time_limits.py` rejects literal suite time limits below five minutes in
`Tests/` and `Examples/Tests/`. CI runs it with the repository checks.

```console
$ uv run scripts/check_time_limits/check_time_limits.py
```

The check reads `.minutes(N)` and `.seconds(N)` with integer literals; a limit
written another way is outside its scope. Its tests include a rejected short
limit and accepted five- and ten-minute limits.

```console
$ uv run --project scripts --locked --group dev pytest scripts/check_time_limits
```
