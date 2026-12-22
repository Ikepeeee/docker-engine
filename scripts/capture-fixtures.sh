#!/usr/bin/env bash
# Record the daemon's answers to the operations the offline tests decode,
# into tests/fixtures. It makes its own container, network and volume,
# labelled, reads only those back, and removes them; what is left that
# names this machine (host name, home, user, ids of the daemon) is
# replaced before it is written.
#
#   DOCKER_HOST=unix:///var/run/docker.sock scripts/capture-fixtures.sh
set -euo pipefail

host=${DOCKER_HOST:-unix:///var/run/docker.sock}
socket=${host#unix://}
api=v1.44
out=$(cd "$(dirname "$0")/.." && pwd)/tests/fixtures
label=docker-engine-fixture
image=alpine:3.20
name=docker-engine-fixture

mkdir -p "$out"

call() { # method path [body] -> answer
  local method=$1 path=$2 body=${3:-}
  if [ -n "$body" ]; then
    curl -fsS --unix-socket "$socket" -X "$method" -H 'Content-Type: application/json' \
      -d "$body" "http://docker/$api$path"
  else
    curl -fsS --unix-socket "$socket" -X "$method" "http://docker/$api$path"
  fi
}

urlencode() { jq -rn --arg v "$1" '$v|@uri'; }

filter=$(urlencode "{\"label\":[\"$label\"]}")

cleanup() {
  curl -sS --unix-socket "$socket" -X DELETE "http://docker/$api/containers/$name?force=true&v=true" >/dev/null || true
  curl -sS --unix-socket "$socket" -X DELETE "http://docker/$api/networks/$name" >/dev/null || true
  curl -sS --unix-socket "$socket" -X DELETE "http://docker/$api/volumes/$name" >/dev/null || true
  curl -sS --unix-socket "$socket" -X DELETE "http://docker/$api/images/$name:build" >/dev/null || true
}
trap cleanup EXIT
cleanup

since=$(date +%s)

# Pull progress, as JSON lines.
call POST "/images/create?fromImage=alpine&tag=3.20" > "$out/image-create.jsonl"

# Build output, as JSON lines.
context=$(mktemp -d)
printf 'FROM %s\nLABEL %s=1\nRUN echo built > /built\n' "$image" "$label" > "$context/Dockerfile"
COPYFILE_DISABLE=1 tar --no-xattrs -C "$context" -cf "$context.tar" Dockerfile
curl -fsS --unix-socket "$socket" -X POST -H 'Content-Type: application/x-tar' \
  --data-binary "@$context.tar" "http://docker/$api/build?t=$name:build&rm=true" > "$out/image-build.jsonl"
rm -rf "$context" "$context.tar"

call POST /volumes/create "{\"Name\":\"$name\",\"Labels\":{\"$label\":\"1\"}}" > "$out/volume-create.json"
call POST /networks/create "{\"Name\":\"$name\",\"Labels\":{\"$label\":\"1\"},\"IPAM\":{\"Config\":[{\"Subnet\":\"172.31.250.0/24\"}]}}" > "$out/network-create.json"
call POST "/containers/create?name=$name" "$(jq -n --arg image "$image" --arg label "$label" --arg name "$name" '{
  Image: $image,
  Cmd: ["sleep", "300"],
  Env: ["GREETING=hello"],
  Labels: {($label): "1"},
  ExposedPorts: {"80/tcp": {}},
  Healthcheck: {Test: ["CMD", "true"], Interval: 1000000000},
  HostConfig: {
    Mounts: [{Type: "volume", Source: $name, Target: "/data"}],
    PortBindings: {"80/tcp": [{HostIp: "127.0.0.1", HostPort: ""}]},
    RestartPolicy: {Name: "no"},
    Memory: 67108864
  },
  NetworkingConfig: {EndpointsConfig: {($name): {Aliases: ["fixture"]}}}
}')" > "$out/container-create.json"
call POST "/containers/$name/start" > /dev/null

exec_id=$(call POST "/containers/$name/exec" '{"Cmd":["sh","-c","echo hi > /tmp/hi"]}' | jq -r .Id)
call POST "/exec/$exec_id/start" '{"Detach":true}' > /dev/null
sleep 2

call GET "/containers/json?all=true&filters=$filter" > "$out/container-list.json"
call GET "/containers/$name/json?size=true" > "$out/container-inspect.json"
call GET "/containers/$name/top" > "$out/container-top.json"
call GET "/containers/$name/changes" > "$out/container-changes.json"
call GET "/exec/$exec_id/json" > "$out/exec-inspect.json"
call GET "/images/$image/json" > "$out/image-inspect.json"
call GET "/images/$image/history" > "$out/image-history.json"
call GET "/images/json?filters=$(urlencode "{\"reference\":[\"$image\"]}")" > "$out/image-list.json"
call GET "/networks/$name" > "$out/network-inspect.json"
call GET "/networks?filters=$filter" > "$out/network-list.json"
call GET "/volumes/$name" > "$out/volume-inspect.json"
call GET "/volumes?filters=$filter" > "$out/volume-list.json"
call GET /version > "$out/system-version.json"
call GET /info > "$out/system-info.json"

# Of the disk usage, only what this script made, and the image.
call GET /system/df | jq --arg label "$label" --arg image "$image" '
  .Images |= map(select((.RepoTags // []) | index($image)))
  | .Containers |= map(select(.Labels[$label]))
  | .Volumes |= map(select((.Labels // {})[$label]))
  | .BuildCache = []' > "$out/system-df.json"

call POST "/containers/$name/stop?t=1" > /dev/null
call POST "/containers/$name/wait" > "$out/container-wait.json"

until=$(date +%s)
call GET "/events?since=$since&until=$until&filters=$filter" > "$out/system-events.jsonl"

# What names this machine.
info=$(jq -c . "$out/system-info.json")
daemon_id=$(jq -r .ID <<<"$info")
daemon_name=$(jq -r .Name <<<"$info")
for f in "$out"/*.json "$out"/*.jsonl; do
  sed -i.bak \
    -e "s|$HOME|/home/user|g" \
    -e "s|$USER|user|g" \
    -e "s|$(hostname)|host|g" \
    -e "s|$daemon_id|00000000-0000-0000-0000-000000000000|g" \
    -e "s|$daemon_name|docker-host|g" \
    "$f"
  rm "$f.bak"
done
jq '.HttpProxy = "" | .HttpsProxy = "" | .NoProxy = "" | .Labels = [] | .RegistryConfig.Mirrors = []' \
  "$out/system-info.json" > "$out/system-info.json.tmp"
mv "$out/system-info.json.tmp" "$out/system-info.json"

for f in "$out"/*.json; do
  jq . "$f" > "$f.tmp" && mv "$f.tmp" "$f"
done

echo "fixtures written to $out"
