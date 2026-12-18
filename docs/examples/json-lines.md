# A passing test that never exercised CRLF

**Clean pass in three rounds.** Abridged from a self-hosted run on
December 16, 2026. Antigravity built the change and Codex reviewed it.

## What needed to work

The Claude Code and Antigravity output parsers read one JSON value per
line. They must accept LF and CRLF records and a final record without a
newline. A literal U+2028, U+2029 or U+0085 inside a string must survive.

Here's the failure in isolation. Python's `splitlines()` treats U+2028 as
a line boundary even inside a JSON string.

```python
import json

record = json.dumps({"text": "a\u2028b"}, ensure_ascii=False) + "\r\n"
print(len(record.splitlines()))  # 2 fragments of one JSON value
print(json.loads(record.split("\n")[0])["text"] == "a\u2028b")  # True
```

## What changed in review

| Round | Builder time | Longest review | Result |
| --- | ---: | ---: | --- |
| 1 | 7m 16s | 5m 44s | All three reviewers noticed that the CLI fixture used `text=True`. Python converted CRLF to LF before either parser saw it. |
| 2 | 17m 41s | 7m 35s | The parsers shared `split_lf_lines` and direct tests supplied raw CRLF. Two reviewers found that `python -O` disabled the new assertions. |
| 3 | 6m 29s | 2m 33s | The tests exited explicitly on failure. The closing reviewer verified that all 12 deliberately broken parser variants failed twice in each of three Python optimization configurations. |

Times exclude the separate verification gate. Reviews ran in parallel.
Two unrelated preflight issues were deferred.

## Try it

Compare the shared splitter in [sinan_defs.py](../../bin/sinan_defs.py)
with the direct parser fixtures in [runner.sh](../../tests/runner.sh).
Run `bash tests/runner.sh` from the repository root.
