# NppGist (macOS)

macOS port of **NppGist** by KvanTTT (Apache-2.0,
https://github.com/KvanTTT/NppGist) for Nextpad++: create, open, update,
rename and delete GitHub gists from the editor.

## What's in the port

- **Manage Gists** window: "All Gists" → gists → files tree (multi-file
  gists expand), pagination (`GistsPerPage`, default 30), secret gists
  tinted. Selecting the root arms *create new gist from the current
  document*; a single-file gist arms *update or add-file*; a changed name
  on a file row arms *update + rename*. Delete removes the gist
  (`DELETE /gists/{id}`) or a single file (`PATCH {"files":{name:null}}`),
  with the upstream confirmation prompts.
- **Open**: fetches the raw content. With *Save to local* (default) the
  file lands under `plugins/Config/NppGist/gists[/<gistId>]/` and opens
  via the host (same replace/Save-As prompts as Windows); otherwise a new
  document receives the content and the gist language maps to the editor
  language where the host supports it (1.1.5+; silently skipped earlier).
- **Token**: stored in the login **Keychain** (service "Nextpad++
  NppGist") — the Windows build kept a DPAPI-encrypted value in the ini,
  which cannot be decrypted here. A *plaintext* `AccessToken=` found in
  `NppGist.ini` is adopted once and scrubbed from the file (migration
  convenience); with a non-default `ApiBase` (GitHub Enterprise or the
  test harness) it is used in memory only.
- Async NSURLSession client (the Windows original blocked the UI thread
  on every request); `ApiBase` override; same `NppGist.ini` keys
  (`SaveToLocal`, `CloseOpenDialog`, `GistsPerPage`, …).

## Deliberate v1.0.0 divergences

- No language popup for filename-extension suggestion; the page number is
  a label with prev/next (not an input); secret-gist colors are a fixed
  system tint (the ini color keys are preserved untouched).
- The clipboard-juggling open path of the Windows build is unnecessary
  (content is set directly).

## Build

```sh
cmake -B build -DCMAKE_BUILD_TYPE=Release
cmake --build build -j8     # also builds build/gist_harness (offline stub tests)
cmake --install build
```
