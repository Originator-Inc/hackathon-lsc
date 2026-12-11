#!/bin/sh
# Sets up local session capsule on a RunPod pod. It must run after every pod start.
# First start, before lsc is on the volume
#   curl -fsSL <base url>/runpod-start.sh | sh
# Later starts run the copy on the volume. Set this line once as the pod start command, so every start runs it
#   bash -c "[ -f /workspace/lsc/app/runpod-start.sh ] && LSC_POD_BOOT=1 timeout 120 sh /workspace/lsc/app/runpod-start.sh >>/workspace/lsc/pod-start.log 2>&1; exec /start.sh"
# The line replaces the image start command, so it ends by running /start.sh, the start script of RunPod images.
# That script starts sshd and Jupyter. Images with another start command need that command instead of /start.sh.
# By hand, sh /workspace/lsc/app/runpod-start.sh
# A pod keeps only /workspace across stop and start. Container disk starts empty, home folder included.
# Steps
#   1. Link ~/.claude to /workspace/.claude, so sessions and the plugin registration stay on the volume.
#      A plain ~/.claude gets merged into /workspace/.claude first, files on the volume win.
#      Same for ~/.codex and /workspace/.codex when Codex is installed, so Codex hooks and sessions stay too.
#      A missing ~/.claude.json comes back from the copy the lsc daemon keeps on the volume,
#      or else from the newest Claude Code backup on the volume.
#      ~/.ssh/id_ed25519 comes back from the copy in $LSC_HOME/ssh. A key already in ~/.ssh gets saved there,
#      and without either key ssh-keygen makes one. So GPU pods made before a pod stop still accept the workstation.
#      Capture never reads $LSC_HOME, so the key stays out of every capsule.
#      Each public key in $LSC_HOME/ssh/authorized_keys goes into ~/.ssh/authorized_keys when missing there.
#      So team login keys survive a pod start, which rebuilds ~/.ssh/authorized_keys from the pod env PUBLIC_KEY alone.
#   2. Install Claude Code when claude is missing, because its program sits on container disk.
#      A pod start installs it in the background, so sshd starts without waiting for the download.
#   3. Install lsc under /workspace/lsc when it is missing. The installer writes the consent record without a prompt,
#      because researchers accept the terms before they get RunPod access.
#   4. Put the lsc and claude commands on PATH again, because /usr/local/bin sits on container disk.
#      Add ~/.local/bin to PATH in ~/.bashrc, because Claude Code expects its folder there and RunPod images leave it out.
#   5. Register the Claude Code plugin again when Claude Code lost the registration.
#   6. After the consent record, set the Claude Code model defaults when lsc never set them,
#      and add the Codex hooks when codex is on PATH and its hooks file lacks them.
#      That covers a consent record written later with lsc init, and Codex installed after lsc.
#      Then write the machine model policy, Fable 5.2 at effort high, into /etc/claude-code/managed-settings.json.
#      That file sits on container disk, so every start writes it again. Claude Code applies it to every user.
#      Then turn on file tracing once, unless lsc trace off turned it off, and install strace in the background.
#   7. Start the lsc daemon in the background. Its first pass packs sessions that the pod stop left open.
#      The daemon also refreshes its copy of ~/.claude.json on the volume every minute.
# Codex is not installed here. The pod setup installs it, before or after this script.
# Run this script before the first claude or codex start. A plain ~/.claude from the Claude Code installer gets merged into the volume.
# Optional env values
#   LSC_HOME         data folder, default /workspace/lsc. Must sit on the volume.
#   LSC_BASE_URL     download address override.
#   LSC_PARTICIPANT  participant id, passed on to the installer.
#   LSC_UPLOAD       upload target, passed on to the installer. A pod's S3 target comes from lsc key add, which keeps the key on the volume.
#   LSC_SKIP_MODEL_DEFAULTS=1, LSC_SKIP_CODEX=1  skip that part of step 6, passed on to the installer too.
#   LSC_SKIP_MODEL_POLICY=1  leave the Claude Code managed settings file alone in step 6.
#   LSC_SKIP_TRACE=1  leave file tracing alone in step 6.
#   LSC_SKIP_CLAUDE_INSTALL=1  skip step 2, for pods that install Claude Code another way.
#   LSC_SKIP_SSH_KEY=1  leave ~/.ssh alone in step 1, workstation key and login keys both.
#   LSC_CLAUDE_INSTALL_URL  Claude Code installer address, default https://claude.ai/install.sh.
#   LSC_POD_BOOT=1   set by the pod start command. A run by hand without it reminds to set that command.
set -eu

# BUILD VALUES
base=${LSC_BASE_URL:-https://originator-inc.github.io/hackathon-lsc/agentorchestrate}
# END BUILD VALUES

say() {
  printf 'lsc pod start, %s\n' "$*"
}
die() {
  printf 'lsc pod start failed, %s\n' "$*" >&2
  exit 1
}

volume=/workspace
[ -d "$volume" ] || die "$volume not found. This script is for RunPod pods, use install.sh elsewhere"

# The Claude Code installer puts claude in ~/.local/bin. RunPod images leave that folder off PATH,
# so without this line step 5 and the installer would skip the plugin registration.
case ":$PATH:" in
  *":$HOME/.local/bin:"*) ;;
  *) if [ -x "$HOME/.local/bin/claude" ]; then PATH=$HOME/.local/bin:$PATH; export PATH; fi ;;
esac

# /tmp sits on container disk, so the marker says the start command ran since this pod start.
boot_marker=/tmp/lsc-pod-boot
if [ "${LSC_POD_BOOT:-}" = 1 ]; then
  say "run by pod start command, $(date -u +%Y-%m-%dT%H:%M:%SZ)"
  : >"$boot_marker"
fi
# Step 3 writes this marker when lsc came onto the volume after this pod start. The start command found no lsc then.
new_marker=/tmp/lsc-new-on-volume
# Prints the start command reminder. Both exits after install call it, so a run by hand always shows it.
remind_boot() {
  [ -f "$boot_marker" ] && return 0
  if [ -f "$new_marker" ]; then
    # A first run on a fresh volume lands here, so the line says what happens next and claims nothing about the pod settings.
    say "lsc came onto the volume after this pod started, so this pod start ran no lsc setup"
    echo "  From the next pod start on, the pod start command runs this script. The pod settings need this line as Container Start Command"
  else
    say "this pod start ran no lsc setup, so the pod start command is missing or failed, see $volume/lsc/pod-start.log"
    echo "  A pod stop then ends capture until someone runs this script again"
    echo "  Set this line as Container Start Command in the pod settings, or in the template the pods come from"
  fi
  echo '  bash -c "[ -f /workspace/lsc/app/runpod-start.sh ] && LSC_POD_BOOT=1 timeout 120 sh /workspace/lsc/app/runpod-start.sh >>/workspace/lsc/pod-start.log 2>&1; exec /start.sh"'
}
home=${LSC_HOME:-$volume/lsc}
export LSC_HOME="$home"
case "$home/" in
  "$volume"/*) ;;
  *) say "warning, LSC_HOME $home is not under $volume, captures vanish on pod stop" ;;
esac
app=$home/app

# Step 1. Agent config folders on the volume.
# Arguments, folder name in the home folder, env name that moves the folder, process name of the agent.
keep_on_volume() {
  name=$1
  env_name=$2
  proc=$3
  eval "moved=\${$env_name:-}"
  if [ -n "$moved" ]; then
    case "$moved/" in
      "$volume"/*) say "$proc config folder is $moved, set by $env_name. Every shell that runs $proc needs that value" ;;
      *) say "warning, $env_name $moved is not under $volume, sessions vanish on pod stop" ;;
    esac
  elif [ -L "$HOME/$name" ]; then
    say "$HOME/$name links to $(readlink "$HOME/$name")"
  elif [ -d "$HOME/$name" ]; then
    # The agent installer or a first agent start makes this folder, so a pod that installs the agent first lands here on every start.
    # Process names come from /proc/<pid>/comm. A running agent holds files in the folder, so it stays then.
    running=
    for comm in /proc/[0-9]*/comm; do
      [ "$(cat "$comm" 2>/dev/null)" = "$proc" ] && running=1 && break
    done
    if [ -n "$running" ]; then
      say "warning, $HOME/$name is a plain folder on container disk and $proc runs, so sessions vanish on pod stop"
      echo "  Quit every $proc, then run this script again"
    else
      # Files on the volume win. The fresh folder adds only what the volume lacks.
      mkdir -p "$volume/$name"
      (cd "$HOME/$name" && tar -cf - .) | (cd "$volume/$name" && tar -xf - --skip-old-files) || die "copy of $HOME/$name to $volume/$name"
      rm -rf "$HOME/$name"
      ln -s "$volume/$name" "$HOME/$name"
      say "merged plain $HOME/$name into $volume/$name and linked it"
    fi
  elif [ -e "$HOME/$name" ]; then
    say "warning, $HOME/$name is neither folder nor link, left as it is"
  else
    mkdir -p "$volume/$name"
    ln -s "$volume/$name" "$HOME/$name"
    say "linked $HOME/$name to $volume/$name"
  fi
}
keep_on_volume .claude CLAUDE_CONFIG_DIR claude
# ~/.claude.json holds the Claude Code account and onboarding state and sits on container disk, so a pod start loses it.
# The lsc daemon copies it to $home/claude.json after onboarding. That copy comes back first.
# Without it, the newest copy in the Claude Code backups folder comes back, which the link keeps on the volume.
# Claude Code writes backups rarely, and one from before onboarding brings the onboarding back.
if [ -z "${CLAUDE_CONFIG_DIR:-}" ] && [ ! -e "$HOME/.claude.json" ]; then
  if [ -s "$home/claude.json" ]; then
    newest=$home/claude.json
  else
    newest=$(ls -t "$HOME"/.claude/backups/.claude.json.backup.* 2>/dev/null | head -1 || true)
  fi
  if [ -n "$newest" ]; then
    cp "$newest" "$HOME/.claude.json"
    chmod 600 "$HOME/.claude.json"
    say "restored $HOME/.claude.json from $newest"
  fi
fi
# Codex only when it is in use, so pods without Codex get no extra folder.
if command -v codex >/dev/null 2>&1 || [ -n "${CODEX_HOME:-}" ] || [ -e "$HOME/.codex" ] || [ -e "$volume/.codex" ]; then
  keep_on_volume .codex CODEX_HOME codex
fi

# ssh key for GPU pods. ~/.ssh sits on container disk, so a pod stop wipes it.
# The working copy sits on container disk with strict modes, because ssh refuses a private key others can read,
# and the volume may ignore chmod. Only id_ed25519 counts, other files in ~/.ssh stay as they are.
# known_hosts stays off the volume, because RunPod reuses address and port pairs and an old entry would block ssh.
# A failure here only prints a warning, because capture setup must go on.
keep_ssh_key() {
  store=$home/ssh
  key=$HOME/.ssh/id_ed25519
  mkdir -p "$HOME/.ssh" || return 1
  chmod 700 "$HOME/.ssh" || return 1
  if [ -s "$store/id_ed25519" ] && [ -s "$store/id_ed25519.pub" ]; then
    if [ ! -e "$key" ]; then
      cp "$store/id_ed25519" "$key" && cp "$store/id_ed25519.pub" "$key.pub" || return 1
      chmod 600 "$key" && chmod 644 "$key.pub" || return 1
      say "restored ssh key $key from $store"
    elif cmp -s "$key" "$store/id_ed25519"; then
      say "ssh key $key matches the copy in $store"
    else
      # Someone put another key in place since this pod start. Both stay.
      say "warning, $key differs from the saved key in $store, both left as they are"
      echo "  GPU pods made with the saved public key need $store/id_ed25519"
    fi
  else
    if [ ! -e "$key" ]; then
      if ! command -v ssh-keygen >/dev/null 2>&1; then
        say "warning, ssh-keygen not found, so no ssh key for GPU pods"
        return 0
      fi
      ssh-keygen -q -t ed25519 -N "" -C "workstation key kept by lsc" -f "$key" </dev/null || return 1
      say "made new ssh key $key"
    fi
    if [ ! -s "$key.pub" ]; then
      say "warning, $key has no $key.pub next to it, so it is not saved"
      return 0
    fi
    mkdir -p "$store" || return 1
    chmod 700 "$store" 2>/dev/null || true
    # A copy cut short by a pod stop would come back broken, so each file lands under a temp name first.
    if cp "$key.pub" "$store/id_ed25519.pub.tmp" && cp "$key" "$store/id_ed25519.tmp"; then
      chmod 600 "$store/id_ed25519.tmp" 2>/dev/null || true
      mv "$store/id_ed25519.pub.tmp" "$store/id_ed25519.pub" && mv "$store/id_ed25519.tmp" "$store/id_ed25519" || return 1
      say "saved ssh key $key to $store, so pod stops keep it"
    else
      rm -f "$store/id_ed25519.tmp" "$store/id_ed25519.pub.tmp"
      return 1
    fi
  fi
  [ -s "$key.pub" ] && say "public key for GPU pods, $(cat "$key.pub")"
  return 0
}
# Login keys for this pod. The RunPod /start.sh writes ~/.ssh/authorized_keys from the pod env PUBLIC_KEY only,
# so a key added by hand is gone after the next pod start.
# Each public key line in $LSC_HOME/ssh/authorized_keys goes into ~/.ssh/authorized_keys when that file lacks it.
# The pod admin edits the list on the volume. This step only adds lines, it never removes one from ~/.ssh.
# A key taken off the list leaves at the next pod start, because every start begins with an empty ~/.ssh.
# /start.sh runs after this script and appends PUBLIC_KEY, so the pod owner key stays in either case.
keep_login_keys() {
  list=$home/ssh/authorized_keys
  [ -f "$list" ] || return 0
  target=$HOME/.ssh/authorized_keys
  mkdir -p "$HOME/.ssh" || return 1
  chmod 700 "$HOME/.ssh" || return 1
  [ -e "$target" ] || : >"$target" || return 1
  chmod 600 "$target" || return 1
  while IFS= read -r line || [ -n "$line" ]; do
    case $line in '' | '#'*) continue ;; esac
    # Key body, the base64 field after the key type. Options in front of the type stay part of the line.
    body=$(printf '%s\n' "$line" | awk '{ for (i = 2; i <= NF; i++) if ($i ~ /^AAAA/) { print $i; exit } }')
    if [ -z "$body" ]; then
      say "warning, a line in $list holds no ssh public key, skipped"
      continue
    fi
    grep -qF -- "$body" "$target" && continue
    # A last line without newline would merge with the new key.
    if [ -s "$target" ] && [ -n "$(tail -c 1 "$target")" ]; then
      echo >>"$target" || return 1
    fi
    printf '%s\n' "$line" >>"$target" || return 1
    name=$(printf '%s\n' "$line" | awk '{ for (i = 2; i <= NF; i++) if ($i ~ /^AAAA/) { s = $(i - 1); for (j = i + 1; j <= NF; j++) s = s " " $j; print s; exit } }')
    say "added login key $name to $target"
  done <"$list"
  return 0
}
if [ "${LSC_SKIP_SSH_KEY:-}" != 1 ]; then
  keep_ssh_key || say "warning, ssh key not kept on the volume, a pod stop loses it"
  keep_login_keys || say "warning, login keys from $home/ssh/authorized_keys not all added"
fi

# Step 2. Claude Code. Its installer puts the program under ~/.local on container disk, so a pod start removes it.
# Account, settings and plugin registration stay on the volume, so a new install finds them.
claude_background=
if [ "${LSC_SKIP_CLAUDE_INSTALL:-}" != 1 ] && ! command -v claude >/dev/null 2>&1; then
  command -v curl >/dev/null 2>&1 || die "curl not found, needed for the Claude Code install"
  command -v bash >/dev/null 2>&1 || die "bash not found, needed for the Claude Code install"
  claude_url=${LSC_CLAUDE_INSTALL_URL:-https://claude.ai/install.sh}
  if [ "${LSC_POD_BOOT:-}" = 1 ] && [ -f "$0" ] && command -v setsid >/dev/null 2>&1; then
    # sshd starts only after this script ends, and the start command stops this script after 120 s.
    # So a pod start hands the install to a second run of this script, in its own session, which timeout does not reach.
    # That run lacks LSC_POD_BOOT, so it installs in the foreground and then checks the plugin registration.
    say "Claude Code missing, installing it in the background. Output follows in this log"
    LSC_POD_BOOT= setsid nohup sh "$0" </dev/null >>"$home/pod-start.log" 2>&1 &
    claude_background=1
  else
    say "installing Claude Code from $claude_url"
    curl -fsSL "$claude_url" | bash || die "Claude Code install"
    case ":$PATH:" in
      *":$HOME/.local/bin:"*) ;;
      *) PATH=$HOME/.local/bin:$PATH; export PATH ;;
    esac
    command -v claude >/dev/null 2>&1 || die "Claude Code install left no claude command"
    say "Claude Code installed, $(claude --version 2>/dev/null || echo version unknown), $(date -u +%Y-%m-%dT%H:%M:%SZ)"
  fi
fi

# Step 3. lsc on the volume.
if [ ! -x "$app/bin/lsc" ]; then
  [ -n "$base" ] || die "lsc is not installed at $app and no download address is known, set LSC_BASE_URL"
  command -v curl >/dev/null 2>&1 || die "curl not found"
  say "installing lsc to $app"
  curl -fsSL "$base/install.sh" | LSC_BASE_URL="$base" sh || die "install.sh"
  : >"$new_marker"
fi
[ -x "$app/bin/lsc" ] || die "install left no $app/bin/lsc"

# Step 4. lsc command. The wrapper in $home/bin calls the copy on the volume.
bindir=/usr/local/bin
if [ ! -w "$bindir" ]; then
  bindir=$HOME/.local/bin
  mkdir -p "$bindir"
fi
if [ ! -e "$bindir/lsc" ] || grep -q 'local session capsule wrapper' "$bindir/lsc" 2>/dev/null; then
  cp "$home/bin/lsc" "$bindir/lsc"
  chmod 755 "$bindir/lsc"
  case ":$PATH:" in
    *":$bindir:"*) say "lsc command in $bindir" ;;
    *) say "lsc command in $bindir, which is not on PATH. Add it, or call $home/bin/lsc" ;;
  esac
else
  say "warning, $bindir/lsc belongs to another program, call $home/bin/lsc instead"
fi
# Claude Code warns in claude doctor when ~/.local/bin is off PATH, and RunPod images leave it off.
# ~/.bashrc sits on container disk, so every pod start adds the line again.
path_line='export PATH="$HOME/.local/bin:$PATH"'
if ! grep -qxF "$path_line" "$HOME/.bashrc" 2>/dev/null; then
  printf '\n# Claude Code program folder, added by lsc\n%s\n' "$path_line" >>"$HOME/.bashrc"
  say "added ~/.local/bin to PATH in ~/.bashrc, new shells pick it up"
fi
# claude command. Shells that skip ~/.bashrc still lack ~/.local/bin, so a link in $bindir lets every shell find claude.
if [ "$bindir" != "$HOME/.local/bin" ] && [ -x "$HOME/.local/bin/claude" ] && [ ! -e "$bindir/claude" ] && [ ! -L "$bindir/claude" ]; then
  ln -s "$HOME/.local/bin/claude" "$bindir/claude"
  say "claude command in $bindir"
fi

# Step 5. Plugin registration. It sits in the config folder, so the link keeps it. This catches a lost one.
if [ -n "$claude_background" ]; then
  say "plugin check follows after the background Claude Code install"
elif command -v claude >/dev/null 2>&1; then
  if claude plugin list --json 2>/dev/null | grep -q "\"readFromFolder\": \"$app\""; then
    say "Claude Code plugin registered"
  elif claude plugin install local-session-capsule --marketplace "$app" --scope user >/dev/null; then
    say "Claude Code plugin registered again"
  else
    say "warning, plugin registration failed, run this line by hand"
    echo "  claude plugin install local-session-capsule --marketplace \"$app\" --scope user"
  fi
elif [ "${LSC_POD_BOOT:-}" = 1 ]; then
  # Reached only with LSC_SKIP_CLAUDE_INSTALL=1. The pod setup then installs Claude Code.
  say "Claude Code not found yet. The registration on the volume applies once it is installed"
else
  say "warning, Claude Code not found, so the plugin is not registered. Install Claude Code, then run this script again"
fi

# Steps 6 and 7 need the consent record first. The installer writes it, so a missing one means init failed or was undone.
if [ ! -f "$home/config.json" ]; then
  say "no consent record. Run lsc init, then run this script again to finish setup and start the daemon"
  remind_boot
  exit 0
fi

# Step 6. Settings the installer sets after the consent record. A record file means lsc set the model defaults before,
# so a later model change by the participant stays.
if [ "${LSC_SKIP_MODEL_DEFAULTS:-}" != 1 ] && [ ! -f "$home/model-defaults.json" ]; then
  "$app/bin/lsc" model-defaults || say "warning, model defaults not set. In Claude Code run /model claude-fable-5-2 and /effort high"
fi
# The policy binds every Claude Code session on the pod, also with a --model flag or a shell ANTHROPIC_MODEL.
# The per-turn model check of lsc still catches what the policy misses.
if [ "${LSC_SKIP_MODEL_POLICY:-}" != 1 ]; then
  "$app/bin/lsc" model-policy || say "warning, model policy not written. The lsc model check still blocks prompts after a turn on another model"
fi
if [ "${LSC_SKIP_CODEX:-}" != 1 ] && command -v codex >/dev/null 2>&1; then
  codex_home=${CODEX_HOME:-$HOME/.codex}
  if grep -q -- '--agent codex' "$codex_home/hooks.json" 2>/dev/null; then
    say "Codex hooks in place"
  else
    "$app/bin/lsc" install-codex || say "warning, Codex hooks not written. Run lsc install-codex"
  fi
fi

# File tracing, so only files agent commands read or wrote get copied. Once per volume, lsc trace off leaves trace/off and keeps it off.
# The prefix path sits on the volume, so it survives a stop. strace sits on container disk, so every start installs it again.
# Installed in the background, Bash calls run untraced until it is there.
if [ "${LSC_SKIP_TRACE:-}" != 1 ]; then
  if [ ! -f "$home/trace/prefix-record.json" ] && [ ! -f "$home/trace/off" ]; then
    "$app/bin/lsc" trace on || say "warning, file tracing not set. Run lsc trace on"
  fi
  if ! command -v strace >/dev/null 2>&1 && command -v apt-get >/dev/null 2>&1 && [ "$(id -u)" = 0 ]; then
    (DEBIAN_FRONTEND=noninteractive apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq strace) </dev/null >>"$home/strace-install.log" 2>&1 &
  fi
fi

# Step 7. Background daemon. A second copy finds the lock held and exits.
# LSC_KEEP_CLAUDE_JSON=1 makes the daemon keep its copy of ~/.claude.json on the volume, see step 1.
# Node resets the ignored hangup signal that nohup sets. A run by hand in a terminal would lose the daemon
# when the terminal closes, so setsid gives the daemon its own session without a terminal.
if command -v setsid >/dev/null 2>&1; then
  LSC_KEEP_CLAUDE_JSON=1 setsid nohup "$app/bin/lsc" daemon </dev/null >>"$home/daemon.out" 2>&1 &
else
  LSC_KEEP_CLAUDE_JSON=1 nohup "$app/bin/lsc" daemon </dev/null >>"$home/daemon.out" 2>&1 &
fi
# A terminal that closes right after this script still reaches the daemon before setsid ran.
# So the script waits until a live daemon holds the lock, at most 5 s.
# The lock pid file holds process id and start time.
i=0
while :; do
  pid=$(cut -d ' ' -f 1 "$home/daemon.lock/pid" 2>/dev/null || true)
  [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null && break
  i=$((i + 1))
  if [ "$i" -gt 50 ]; then
    say "warning, no daemon holds the lock after 5 s, see $home/daemon.out"
    break
  fi
  sleep 0.1
done
say "daemon started, log in $home/lsc.log and $home/daemon.out"
remind_boot
