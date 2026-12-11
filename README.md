# hackathon-lsc

Download pages and builds of lsc for hackathons, served by GitHub Pages from `docs/` at
https://originator-inc.github.io/hackathon-lsc/.

Each hackathon gets one folder, `docs/<short id>/`, holding the `dist/` of its lsc build. The build writes the
download page, `index.html`, and the terms page, `TERMS.html`, so nothing here is branded by hand.

## Publish a hackathon

1. Add the hackathon on the capture page, Upload page tab, and make its upload key `hackathon-<short id>`.
2. Build lsc from branch `lsc-hackathon` of Originator-Inc/session-capture, base url this folder:

   ```sh
   LSC_EVENT_FILE=<event file> LSC_KEY_DIR=<key folder> LSC_EVENT_CODE=<code> \
     sh package/build.sh https://originator-inc.github.io/hackathon-lsc/<short id>
   ```

3. Copy `dist/` to `docs/<short id>/`, commit and push.
4. Give the organisers the page address, `https://originator-inc.github.io/hackathon-lsc/<short id>/`, and the event code.

The event code never goes in this repo. The archives hold lsc and the upload key sealed with it, so the files here
are safe to serve in public. The event file names the event and its organiser, see the session-capture README.
