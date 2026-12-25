# GistProbe — in-app test package for NppGist.macos

Offline verification already done by the porting fork:
`tests/gist_harness.mm` (built as `build/gist_harness`, also a ctest) —
**18/18 ALL PASS**: loopback GitHub stub, list/parse (multi-file + secret +
unnamed gists), Bearer auth header, per_page, raw fetch, create/rename/
file-delete/gist-delete request shapes, API error surface, safe filenames.

## In-app probe (orchestrator only) — NO real network

The probe embeds the same loopback stub on **fixed port 56177** and starts
it in its own `setInfo`, so the plugin only ever talks to 127.0.0.1.

1. Install the plugin (`cmake --install build`) and the probe
   (`probe/GistProbe.dylib`, prebuilt universal) to `plugins/GistProbe/`.
2. Seed `plugins/Config/NppGist.ini` BEFORE launch with EXACTLY:

   ```ini
   [Settings]
   ApiBase=http://127.0.0.1:56177
   AccessToken=probetoken
   SaveToLocal=1
   ```

   With a non-default ApiBase the plugin adopts the token IN MEMORY ONLY —
   nothing is written to the Keychain.
3. `mkdir -p /tmp/claude-502/cs-probe`, clear stale `gist-probe-done`/`.log`.
4. Launch; wait for `/tmp/claude-502/cs-probe/gist-probe-done` (~10 s);
   read `gist-probe.log`.

### Expected PASS list (8)

- Manage Gists invoked
- Manage Gists outline found (no token prompt — ini adopted)
- stub gists + files listed (5 rows expanded)
- stub served the list request
- single-file gist row present
- Open button armed
- gist opened as a local file tab
- tab holds the raw gist content

RESULT: `ALL PASS`.

### Cleanup

- Remove `plugins/GistProbe/` and `/tmp/claude-502/cs-probe/gist-*`.
- Remove the seeded `plugins/Config/NppGist.ini` (it contains the test
  ApiBase/token) and `plugins/Config/NppGist/` (downloaded gist copies).
- The Keychain is untouched by the probe run.

### Worth a manual glance in the visual pass

Access Token dialog (stores to Keychain against real GitHub); Save on the
"All Gists" root creating a real gist; update/rename/delete confirm flows;
secret-gist orange tint; pagination with >30 gists.
