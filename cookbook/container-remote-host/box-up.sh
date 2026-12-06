#!/bin/sh
# box-up.sh: bring the container up, install agterm-server in it over ssh, and open its remote window with a session.
set -eu

here=$(cd "$(dirname "$0")" && pwd)
box=${AGT_BOX:-agterm-box}
port=${AGT_BOX_SSH_PORT:-2222}
key=${AGT_BOX_KEY:-$HOME/.ssh/id_ed25519.pub}
work=${AGT_BOX_WORK:-$here/work}
agtermctl=${AGTERMCTL:-agtermctl}

[ -r "$key" ] || { echo "box-up: no public key at $key; set AGT_BOX_KEY" >&2; exit 1; }
mkdir -p "$work"
AGT_BOX=$box AGT_BOX_SSH_PORT=$port AGT_BOX_WORK=$work docker compose -f "$here/compose.yaml" -p "$box" up -d --build

# agterm-server's installer needs the lingering user's systemd manager, which comes up a few seconds after the container
tries=0
until docker exec "$box" test -S /run/user/2000/systemd/private 2>/dev/null; do
    tries=$((tries + 1))
    [ "$tries" -lt 60 ] || { echo "box-up: $box's systemd user manager did not come up in 60 s" >&2; exit 1; }
    sleep 1
done

docker exec -i "$box" sh -c 'install -d -m 700 -o agterm -g agterm /home/agterm/.ssh &&
    cat > /home/agterm/.ssh/authorized_keys && chown agterm:agterm /home/agterm/.ssh/authorized_keys &&
    chmod 600 /home/agterm/.ssh/authorized_keys' < "$key"

# a recreated container has new host keys, so the box keeps a known_hosts file of its own and starts it afresh
rm -f "$HOME/.ssh/known_hosts.$box"
tries=0
until ssh -o BatchMode=yes -o ConnectTimeout=3 "$box" true 2>/dev/null; do
    tries=$((tries + 1))
    [ "$tries" -lt 90 ] || { echo "box-up: ssh $box does not answer; check the Host $box block in ~/.ssh/config" >&2; exit 1; }
    sleep 1
done

# server install reinstalls even the same version, restarting the server under an open window: install only when none answers
if ! docker exec -u agterm -e XDG_RUNTIME_DIR=/run/user/2000 "$box" /home/agterm/.local/bin/agtermctl version >/dev/null 2>&1; then
    # 0 installed, 3 installed with incomplete agent hooks
    code=0
    "$agtermctl" server install "$box" || code=$?
    [ "$code" -eq 0 ] || [ "$code" -eq 3 ] || exit "$code"
fi

window=$("$agtermctl" window remote open "$box")
# the window answers tree once its server connects
tries=0
until tree=$("$agtermctl" tree --window "$window" --json 2>/dev/null); do
    tries=$((tries + 1))
    [ "$tries" -lt 30 ] || { echo "box-up: the $box window did not connect in 30 s" >&2; exit 1; }
    sleep 1
done
# a fresh server has an empty workspace: give it a session so the window opens on a shell
case $tree in
    *'"surfaces"'*) ;;
    *)
        # a server that just started has no workspace yet for a moment
        tries=0
        until "$agtermctl" session new --window "$window" --name "$box" --cwd /home/agterm/work >/dev/null 2>&1; do
            tries=$((tries + 1))
            [ "$tries" -lt 15 ] || { echo "box-up: could not create a session in the $box window" >&2; exit 1; }
            sleep 1
        done ;;
esac
echo "$window"
