#!/bin/sh
# Installs the hackathon build of local session capsule for one participant. Run it with
#   curl -fsSL <base url>/install.sh | sh
# Steps
#   1. Download the archive for this OS and CPU, check its sha256.
#   2. Unpack plugin and node runtime into $LSC_HOME/app. A rerun replaces that folder.
#      A sealed build splits the download. The platform archive holds only the node runtime, the lsc code
#      comes in lsc-<version>-app.sealed, encrypted with the event code. The installer asks for the code here,
#      before the terms, and opens the sealed archive with the bundled node. Three wrong codes stop the install.
#   3. Show TERMS.md and ask for yes. Ask for the participant email twice. A no stops the install
#      and removes the unpacked folder. A rerun with a consent record asks again, because the terms may have changed.
#   4. Register the Claude Code plugin for this user, or update it to this version.
#   5. Write the consent record with the email as participant. Nothing gets captured before the record exists.
#   6. Ask for the event code, unless step 2 got it, open the sealed event key the archive carries, store it,
#      then prove it with one test upload. Three wrong codes skip the key, capture then stays local.
#   7. After the consent record, add lsc hooks to Codex when codex is on PATH. Codex runs them once the participant trusts them.
#   7b. After the consent record, turn on file tracing. Claude Code gets a shell prefix in its user settings,
#      so Bash tool calls run traced. When codex is on PATH, zsh and bash get a codex function that runs lsc codex.
#      On Linux without strace, install it, as root directly, else with sudo after a question.
#      ~/.zshrc gets the line that loads shell capture, on by default since 0.7.8-hackathon.10.
#      lsc uninstall takes the prefix, the function and the line out.
#   8. After the consent record on macOS, load the lsc daemon as launchd agent when an upload target is set.
#      Daemon retries failed uploads and packs sessions whose watcher died, for example after a reboot.
# The hackathon build leaves Claude Code model and effort settings alone.
# Optional env values
#   LSC_HOME         data folder, default ~/.local-session-capsule.
#   LSC_PARTICIPANT  participant email, skips the email prompt.
#   LSC_EXPERT_NETWORK=yes|no  answer to the optional Expert Network question, skips it.
#   LSC_LINKEDIN     LinkedIn profile address for an Expert Network member, skips that prompt.
#   LSC_EVENT_CODE   event code from the organisers, skips the code prompt.
#   LSC_ACCEPT_TERMS=yes  accept TERMS.md without a prompt. The download page's install line sets it, the participant ticked the terms there.
#   LSC_IDENTITY     identity token from the download page's registration. Stored with the consent record,
#                    uploaded beside every part. The download page's install line sets it with the values above.
#   LSC_UPLOAD       upload target for lsc init, an absolute folder. An S3 target comes from the bundled key.
#   LSC_SKIP_KEY=1     store no upload key, skips step 6. Capsules then stay on this machine.
#   LSC_SKIP_CODEX=1   leave the Codex hooks file alone, skips step 7.
#   LSC_SKIP_TRACE=1   leave Claude Code settings and shell startup files alone, skips step 7b.
#   LSC_SKIP_DAEMON=1  load no launchd agent, skips step 8.
# curl download sets no macOS quarantine flag, so Gatekeeper lets the bundled binaries run.
set -eu

# BUILD VALUES
base=${LSC_BASE_URL:-https://originator-inc.github.io/hackathon-lsc/agentorchestrate}
version=0.7.8-hackathon.16
sums="5abd80abad5b6525012892cdb4f77f44d25b58ea8807fd89f3e1b5328fb01c3b lsc-0.7.8-hackathon.16-app.sealed
ccf0f20851a28dcbc8f56fbf145e7c7ca3e62de52612a805465905c922a8d6a4 lsc-0.7.8-hackathon.16-darwin-arm64.tar.gz
63a8986959b4316b2102fdf25990621760b16725860841b78a203a373b6eb179 lsc-0.7.8-hackathon.16-darwin-x64.tar.gz
da502529553d7c49e131e2cfaac79f0062231f585ff09151c337602de3000587 lsc-0.7.8-hackathon.16-linux-x64.tar.gz
4f11d7c51b0eea39c6b2f8bcb944052a7183489ae4f23e3bece64cc875307f8a lsc-0.7.8-hackathon.16-linux-arm64.tar.gz
"
event_during="the agent-orchestrate-hackathon"
# END BUILD VALUES

say() {
  printf 'lsc install, %s\n' "$*"
}
die() {
  printf 'lsc install failed, %s\n' "$*" >&2
  exit 1
}

case "$(uname -s)-$(uname -m)" in
  Darwin-arm64) platform=darwin-arm64 ;;
  Darwin-x86_64) platform=darwin-x64 ;;
  Linux-x86_64 | Linux-amd64) platform=linux-x64 ;;
  Linux-aarch64 | Linux-arm64) platform=linux-arm64 ;;
  *) die "no build for $(uname -s) $(uname -m)" ;;
esac
[ -n "$base" ] || die "no download address, set LSC_BASE_URL"
for tool in curl tar; do
  command -v "$tool" >/dev/null 2>&1 || die "$tool not found"
done

home=${LSC_HOME:-$HOME/.local-session-capsule}
# Fixed folder, because Claude Code keeps the plugin source path and refuses a changed one.
app=$home/app
archive=lsc-$version-$platform.tar.gz
want=$(printf '%s' "$sums" | awk -v f="$archive" '$2 == f { print $1 }')
[ -n "$want" ] || die "this installer lists no archive for $platform"
# A sealed build lists the app archive too.
app_archive=lsc-$version-app.sealed
app_want=$(printf '%s' "$sums" | awk -v f="$app_archive" '$2 == f { print $1 }')

# curl | sh feeds this script on stdin, so answers come from the terminal.
tty=
(exec </dev/tty) 2>/dev/null && tty=/dev/tty

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
fetch() {
  say "downloading $1"
  curl -fsSL "$base/$1" -o "$tmp/$1" || die "download of $base/$1"
  if command -v sha256sum >/dev/null 2>&1; then
    got=$(sha256sum "$tmp/$1" | awk '{ print $1 }')
  else
    got=$(shasum -a 256 "$tmp/$1" | awk '{ print $1 }')
  fi
  [ "$got" = "$2" ] || die "$1 has sha256 $got, installer expects $2"
}
fetch "$archive" "$want"
[ -z "$app_want" ] || fetch "$app_archive" "$app_want"

mkdir -p "$home"
rm -rf "$app.new"
mkdir "$app.new"
tar -xzf "$tmp/$archive" -C "$app.new"
"$app.new/runtime/node" --version >/dev/null 2>&1 || die "bundled node does not run on this machine"

# Sealed build. Opens lsc-sealed-file/1 like src/sealed.ts, same code normalising and scrypt values.
# The code reaches node through the environment, never as a process argument. Exit 3 means a wrong code.
open_app() {
  LSC_EVENT_CODE=$1 "$app.new/runtime/node" -e '
    const c = require("node:crypto"), fs = require("node:fs")
    const s = JSON.parse(fs.readFileSync(process.argv[1], "utf8"))
    if (s.format !== "lsc-sealed-file/1") { console.error("unknown format " + s.format); process.exit(1) }
    const code = (process.env.LSC_EVENT_CODE || "").trim().toLowerCase().replace(/\s+/g, "")
    const key = c.scryptSync(code, Buffer.from(s.salt, "base64"), 32, { N: 1 << 15, r: 8, p: 1, maxmem: 64 * 1024 * 1024 })
    let plain
    try {
      const d = c.createDecipheriv("aes-256-gcm", key, Buffer.from(s.iv, "base64"))
      d.setAuthTag(Buffer.from(s.tag, "base64"))
      plain = Buffer.concat([d.update(Buffer.from(s.data, "base64")), d.final()])
    } catch { process.exit(3) }
    fs.writeFileSync(process.argv[2], plain)
  ' "$tmp/$app_archive" "$tmp/app.tar.gz"
}
if [ -n "$app_want" ]; then
  opened=
  tries=0
  while [ -z "$opened" ] && [ "$tries" -lt 3 ]; do
    tries=$((tries + 1))
    code=${LSC_EVENT_CODE:-}
    if [ -z "$code" ] || [ "$tries" -gt 1 ]; then
      [ -n "$tty" ] || { rm -rf "$app.new"; die "no terminal to ask for the event code, set LSC_EVENT_CODE"; }
      printf 'lsc install, event code from the organisers: '
      read -r code <"$tty" || code=
    fi
    if open_app "$code"; then
      opened=1
    else
      say "that event code does not open lsc"
    fi
  done
  [ -n "$opened" ] || { rm -rf "$app.new"; die "no working event code. Ask the organisers for it and run the installer again"; }
  tar -xzf "$tmp/app.tar.gz" -C "$app.new"
  rm -f "$tmp/app.tar.gz"
  # Step 6 opens the event key with the same code and asks no second time.
  LSC_EVENT_CODE=$code
fi
# Hooks run with Claude Code's environment, which may lack LSC_HOME. The launcher reads this file then.
printf '%s\n' "$home" >"$app.new/runtime/home"
rm -rf "$app.old"
[ -d "$app" ] && mv "$app" "$app.old"
mv "$app.new" "$app"
rm -rf "$app.old"
say "unpacked version $version to $app"

# Step 3. Terms and email.
quit() {
  rm -rf "$app"
  die "$*"
}
# TERMS.md is markdown. The terminal gets it without markdown marks, labels in bold, wrapped to the window.
render_terms() {
  awk -v w="$1" -v bold="$2" '
    function vis(s) { gsub(/\033\[[0-9;]*m/, "", s); return length(s) }
    function wrap(text, first, rest,    n, words, i, line, cur, empty) {
      n = split(text, words, / +/)
      line = first
      cur = length(first)
      empty = 1
      for (i = 1; i <= n; i++) {
        if (words[i] == "") continue
        if (empty) { line = line words[i]; cur += vis(words[i]); empty = 0 }
        else if (cur + 1 + vis(words[i]) > w) { line = line "\n" rest words[i]; cur = length(rest) + vis(words[i]) }
        else { line = line " " words[i]; cur += 1 + vis(words[i]) }
      }
      print line
    }
    function marks(s) {
      while (match(s, /\*\*[^*]+\*\*/)) s = substr(s, 1, RSTART - 1) B substr(s, RSTART + 2, RLENGTH - 4) N substr(s, RSTART + RLENGTH)
      gsub(/`/, "", s)
      return s
    }
    BEGIN { B = bold ? "\033[1m" : ""; N = bold ? "\033[0m" : "" }
    /^# / { print B substr($0, 3) N; next }
    /^[0-9]+\. / { match($0, /^[0-9]+\. /); num = sprintf("%-4s", substr($0, 1, RLENGTH - 1)); wrap(marks(substr($0, RLENGTH + 1)), num, "    "); next }
    /^ +- / { sub(/^ +- /, ""); wrap(marks($0), "    - ", "      "); next }
    /^$/ { print ""; next }
    { wrap(marks($0), "", "") }
  ' "$app/TERMS.md"
}
if [ "${LSC_ACCEPT_TERMS:-}" != yes ]; then
  [ -n "$tty" ] || quit "no terminal to show the terms, set LSC_ACCEPT_TERMS=yes after reading $base/TERMS.md"
  cols=$(stty size <"$tty" 2>/dev/null | awk '{print $2}')
  case $cols in '' | *[!0-9]*) cols=80 ;; esac
  width=$((cols - 2))
  [ "$width" -le 88 ] || width=88
  [ "$width" -ge 40 ] || width=40
  bold=0
  [ -t 1 ] && bold=1
  echo
  # With a browser the terms show there only, the terminal waits. lsc page exits 4 when it opened nothing,
  # as over ssh or on a machine without a desktop. Then the terminal shows the summary and the full terms on request.
  if "$app/bin/lsc" page terms --out "$app/TERMS.html" --open; then
    printf 'lsc install, opening the terms in your browser. Read them, then press Enter to continue '
    read -r _ <"$tty" || true
    printf 'lsc install, type yes to accept the terms and start capture: '
    read -r answer <"$tty" || answer=
  else
    say "lsc records your agent sessions during $event_during. In short"
    echo
    if [ "$bold" = 1 ]; then "$app/bin/lsc" page summary --width "$width" --bold; else "$app/bin/lsc" page summary --width "$width"; fi
    say "the full terms, 12 items, are at $base/TERMS.md"
    while :; do
      printf 'lsc install, type yes to accept the full terms and start capture, or r to read them here: '
      read -r answer <"$tty" || answer=
      [ "$answer" = r ] || break
      if command -v less >/dev/null 2>&1; then
        render_terms "$width" "$bold" >"$app/TERMS.txt"
        less -R -X -P"Space shows more, b goes back, q closes the terms" "$app/TERMS.txt" <"$tty" >"$tty" || render_terms "$width" 0
        rm -f "$app/TERMS.txt"
      else
        render_terms "$width" 0
      fi
      echo
    done
  fi
  [ "$answer" = yes ] || quit "terms not accepted, nothing installed"
fi
participant=$(printf '%s' "${LSC_PARTICIPANT:-}" | tr '[:upper:]' '[:lower:]' | tr -d ' ')
if [ -z "$participant" ]; then
  [ -n "$tty" ] || quit "no terminal to ask for the email, set LSC_PARTICIPANT"
  tries=0
  while :; do
    tries=$((tries + 1))
    [ "$tries" -le 3 ] || quit "no matching email after 3 tries"
    printf 'lsc install, email you registered for the hackathon with: '
    read -r first <"$tty" || first=
    printf 'lsc install, same email again: '
    read -r second <"$tty" || second=
    first=$(printf '%s' "$first" | tr '[:upper:]' '[:lower:]' | tr -d ' ')
    second=$(printf '%s' "$second" | tr '[:upper:]' '[:lower:]' | tr -d ' ')
    if [ "$first" != "$second" ]; then
      say "the two emails differ, try again"
      continue
    fi
    case "$first" in
      ?*@?*.?*) participant=$first && break ;;
      *) say "$first is no email address, try again" ;;
    esac
  done
fi
case "$participant" in
  ?*@?*.?*) ;;
  *) quit "$participant is no email address" ;;
esac
say "terms accepted, participant $participant"

# Optional Expert Network. Members give a LinkedIn profile address, it travels with the email in every manifest.
# The question needs a y or n. Only a no skips the LinkedIn address, a yes asks until a profile address comes.
# No terminal and no env answer means no. A rerun asks again, a no clears an earlier yes.
linkedin_ok() {
  case "$1" in
    *linkedin.com/in/?*) return 0 ;;
    *) return 1 ;;
  esac
}
network=$(printf '%s' "${LSC_EXPERT_NETWORK:-}" | tr '[:upper:]' '[:lower:]')
if [ -z "$network" ] && [ -n "$tty" ]; then
  echo
  say "optional, join the Originator Expert Network?"
  echo "  Originator shares members' names and job titles with the frontier AI labs it works with,"
  echo "  so their teams can see your expertise. Originator may also contact you about paid research work."
  echo "  Members give their LinkedIn profile address. Leave anytime by emailing felix.brockmeier@originator.inc."
  while :; do
    printf 'lsc install, join, y or n: '
    read -r network <"$tty" || quit "no answer to the Expert Network question"
    network=$(printf '%s' "$network" | tr '[:upper:]' '[:lower:]' | tr -d ' ')
    case "$network" in
      y | yes | n | no) break ;;
      *) say "answer y to join or n to skip" ;;
    esac
  done
fi
[ -n "$network" ] || network=no
linkedin=
case "$network" in
  y | yes)
    linkedin=$(printf '%s' "${LSC_LINKEDIN:-}" | tr -d ' ')
    while ! linkedin_ok "$linkedin"; do
      [ -n "$tty" ] || quit "joining the Expert Network needs LSC_LINKEDIN with a LinkedIn profile address, such as linkedin.com/in/your-name"
      [ -n "$linkedin" ] && say "$linkedin is no LinkedIn profile address, it looks like linkedin.com/in/your-name"
      printf 'lsc install, your LinkedIn profile address: '
      read -r linkedin <"$tty" || quit "no LinkedIn profile address"
      linkedin=$(printf '%s' "$linkedin" | tr -d ' ')
    done
    # One spelling for every member, https://www.linkedin.com/in/<name>.
    linkedin="https://www.linkedin.com/in/${linkedin#*linkedin.com/in/}"
    linkedin=${linkedin%%\?*}
    linkedin=${linkedin%/}
    say "joined the Expert Network with $linkedin"
    ;;
  n | no) say "not joining the Expert Network" ;;
  *) quit "LSC_EXPERT_NETWORK is $network, set yes or no" ;;
esac

# Command for the terminal. A wrapper, not a symlink, so the launcher finds its own folder.
mkdir -p "$home/bin"
printf '#!/bin/sh\n# local session capsule wrapper\nexec "%s/bin/lsc" "$@"\n' "$app" >"$home/bin/lsc"
chmod 755 "$home/bin/lsc"
lsc=$home/bin/lsc
case ":$PATH:" in
  *":$HOME/.local/bin:"*)
    if [ ! -e "$HOME/.local/bin/lsc" ] || grep -q 'local session capsule wrapper' "$HOME/.local/bin/lsc" 2>/dev/null; then
      cp "$home/bin/lsc" "$HOME/.local/bin/lsc"
      lsc=lsc
    fi
    ;;
esac

plugin=local-session-capsule@local-session-capsule
# Claude Code on PATH first. A participant with only the Claude desktop app has no claude command,
# the app ships its own Claude Code, so its newest copy registers the plugin. The Code tab then loads it.
claude_bin=$(command -v claude 2>/dev/null || true)
if [ -z "$claude_bin" ] && [ "${platform%%-*}" = darwin ]; then
  claude_bin=$(ls -td "$HOME/Library/Application Support/Claude/claude-code"/*/*/claude.app/Contents/MacOS/claude 2>/dev/null | head -1)
  [ -n "$claude_bin" ] && [ -x "$claude_bin" ] || claude_bin=
fi
claude() { "$claude_bin" "$@"; }
if [ -n "$claude_bin" ]; then
  # Install is a no-op when the plugin is there already. Then update copies a newer version into Claude Code's plugin cache.
  # claude plugin redraws progress lines in place, which garbles the installer output. Its output goes to a log, shown only on failure.
  plugin_log=$home/plugin-install.log
  if { claude plugin install local-session-capsule --marketplace "$app" --scope user &&
    claude plugin marketplace update local-session-capsule &&
    claude plugin update "$plugin" --scope user; } >"$plugin_log" 2>&1 </dev/null; then
    say "Claude Code plugin registered at version $version, new sessions load it"
  else
    cat "$plugin_log" >&2
    say "plugin registration failed, run this line by hand"
    echo "  claude plugin install local-session-capsule --marketplace \"$app\" --scope user"
  fi
else
  say "Claude Code not found. After installing Claude Code or the Claude desktop app, run this installer again"
fi

set -- --participant "$participant"
# Shell capture is on by default since 0.8.2, the terms cover it.
if [ -n "$linkedin" ]; then set -- "$@" --opt-in shell,expert-network --linkedin "$linkedin"; else set -- "$@" --opt-in shell; fi
[ -n "${LSC_IDENTITY:-}" ] && set -- "$@" --identity "$LSC_IDENTITY"
[ -n "${LSC_UPLOAD:-}" ] && set -- "$@" --upload "$LSC_UPLOAD"
# lsc init explains where capsules go. The terms said it already, so its output goes to a log, shown on failure.
"$app/bin/lsc" init "$@" --yes </dev/null >"$home/init.log" 2>&1 || { cat "$home/init.log" >&2; die "consent record not written, run the installer again"; }

# Steps 6 to 8 change other programs or send data, so they wait for the consent record.
if [ -f "$home/config.json" ]; then
  # Step 6. One event key for every participant. The server tells participants apart by the email in each part.
  # The key opens into a private temp folder, lsc key add copies the files into its key folder, then the temp folder goes.
  if [ "${LSC_SKIP_KEY:-}" = 1 ]; then
    say "upload key skipped, LSC_SKIP_KEY=1. Capsules stay on this machine"
  elif [ -f "$app/credentials-url" ]; then
    # Builds from 0.7.8-hackathon.16 carry no key (FAC-4632). The identity token from the download page buys
    # credentials that write only to this participant's folder, one hour at a time.
    if [ -z "${LSC_IDENTITY:-}" ]; then
      say "no identity token. Register on the download page and run the install line it shows. Sessions stay on this machine until then"
    elif "$app/bin/lsc" key identity --url "$(cat "$app/credentials-url")" >/dev/null && "$app/bin/lsc" key check; then
      say "upload works, each turn uploads after it ends"
    else
      say "upload failed. Sessions still get captured on this machine. Tell the organisers and send the output of $lsc status"
    fi
  elif [ -f "$app/key.sealed" ]; then
    keydir=$(mktemp -d)
    chmod 700 "$keydir"
    opened=
    tries=0
    while [ -z "$opened" ] && [ "$tries" -lt 3 ]; do
      tries=$((tries + 1))
      code=${LSC_EVENT_CODE:-}
      if [ -z "$code" ] || [ "$tries" -gt 1 ]; then
        [ -n "$tty" ] || break
        printf 'lsc install, event code from the organisers: '
        read -r code <"$tty" || code=
      fi
      if LSC_EVENT_CODE=$code "$app/bin/lsc" key open --in "$app/key.sealed" --out "$keydir" >/dev/null; then
        opened=1
      else
        say "that event code does not open the key"
      fi
    done
    if [ -z "$opened" ]; then
      say "no working event code. Sessions get captured on this machine only. Run the installer again with the code"
    elif "$app/bin/lsc" key add --cert "$keydir/cert.pem" --private-key "$keydir/key.pem" --profile "$keydir/profile" >/dev/null &&
      "$app/bin/lsc" key check; then
      say "upload key works, each turn uploads after it ends"
    else
      say "upload key failed. Sessions still get captured on this machine. Tell the organisers and send the output of $lsc status"
    fi
    rm -rf "$keydir"
  else
    say "this archive carries no upload key. Capsules stay on this machine"
  fi

  # A rerun replaces the lsc entries in the Codex hooks file and keeps every other hook.
  if [ "${LSC_SKIP_CODEX:-}" = 1 ]; then
    say "Codex hooks skipped, LSC_SKIP_CODEX=1"
  elif command -v codex >/dev/null 2>&1; then
    # install-codex prints how to trust the hooks. The next steps carry that, so its output goes to a log.
    if "$app/bin/lsc" install-codex >"$home/codex-install.log" 2>&1; then
      say "Codex hooks written. Trust them in Codex, else your Codex sessions do not count. The next steps show how"
    else
      cat "$home/codex-install.log" >&2
      say "Codex hooks not written. Run $lsc install-codex"
    fi
  fi

  # Tracing tells lsc which files outside the project agent commands read or wrote. Only those get copied.
  if [ "${LSC_SKIP_TRACE:-}" = 1 ]; then
    say "file tracing skipped, LSC_SKIP_TRACE=1"
  else
    "$app/bin/lsc" trace on || say "Claude Code tracing not set. Run $lsc trace on"
    if [ "${LSC_SKIP_CODEX:-}" != 1 ] && command -v codex >/dev/null 2>&1; then
      "$app/bin/lsc" trace codex-shell || say "codex function not added. Start Codex with $lsc codex"
    fi
    # Linux traces with strace. Pods get it from runpod-start.sh, laptops here.
    if [ "$(uname -s)" = Linux ] && ! command -v strace >/dev/null 2>&1; then
      get=""
      if command -v apt-get >/dev/null 2>&1; then get="apt-get install -y -qq strace || { apt-get update -qq && apt-get install -y -qq strace; }"
      elif command -v dnf >/dev/null 2>&1; then get="dnf install -y -q strace"
      elif command -v yum >/dev/null 2>&1; then get="yum install -y -q strace"
      elif command -v zypper >/dev/null 2>&1; then get="zypper --non-interactive install strace"
      elif command -v pacman >/dev/null 2>&1; then get="pacman -S --noconfirm strace"
      fi
      if [ -z "$get" ]; then
        say "strace missing and no known package manager. Bash calls and Codex run untraced until you install strace"
      elif [ "$(id -u)" = 0 ]; then
        sh -c "$get" >/dev/null 2>&1 </dev/null || say "strace install failed. Bash calls and Codex run untraced until you install strace"
      elif command -v sudo >/dev/null 2>&1 && (exec </dev/tty) 2>/dev/null; then
        printf 'lsc install, file tracing on Linux needs strace. Install it now with sudo? sudo may ask for your password. [Y/n] '
        read -r answer </dev/tty || answer=n
        case $answer in
          n | N | no | No) say "strace skipped. Bash calls and Codex run untraced until you install strace" ;;
          *) sudo sh -c "$get" </dev/tty || say "strace install failed. Bash calls and Codex run untraced until you install strace" ;;
        esac
      else
        say "strace missing and no sudo or terminal to ask. Bash calls and Codex run untraced until you install strace"
      fi
    fi
    # Shell capture is on by default. lsc init writes the switch, the zsh line loads the hook.
    if [ -f "$home/shell/enabled" ]; then
      "$app/bin/lsc" trace zsh-line || say "shell capture line not added. Run $lsc trace zsh-line"
    fi
  fi

  # Every SessionStart runs one daemon pass, enough while capsules stay on this machine.
  # With an upload target the launchd agent sends leftover capsules without waiting for the next session.
  if [ "$(uname -s)" = Darwin ] &&
    "$app/runtime/node" -e 'process.exit(JSON.parse(require("node:fs").readFileSync(process.argv[1], "utf8")).upload ? 0 : 1)' "$home/config.json"; then
    if [ "${LSC_SKIP_DAEMON:-}" = 1 ]; then
      say "daemon skipped, LSC_SKIP_DAEMON=1. Start it later with $lsc install-daemon --load"
    else
      "$app/bin/lsc" install-daemon --load || say "daemon not started. Run $lsc install-daemon --load"
    fi
  fi
fi

echo
# Next steps for Claude Code, Codex and other agents. With a browser they show there only, else in the terminal.
tips=$home/tips.html
if "$app/bin/lsc" page tips --out "$tips" --open; then
  say "done. Opening the next steps in your browser, for Claude Code, the Claude app and Codex"
else
  say "done. Next steps"
  echo
  tips_width=
  [ -n "$tty" ] && tips_width=$( (stty size <"$tty") 2>/dev/null | awk '{print $2 - 2}')
  case $tips_width in '' | *[!0-9]*) tips_width=78 ;; esac
  "$app/bin/lsc" page tips --text --width "$tips_width"
  echo "  The lsc command sits at $lsc, in case your shell does not find lsc yet."
fi
