# shellcheck shell=bash
#
# End-to-end with plain images only (nginx, curl and a local registry): no starter
# checkout, so it runs anywhere Docker does, CI included. Sourced by tests/run.sh
# (E2E=1), which provides the harness (check, refuses, ok, not_ok, new_katap, katap).
#
# Two projects, isoa and isob, each an API (the spa type, an nginx that answers with
# the address it sees and the X-Forwarded-For it got) and a server-rendered app (the
# node-ssr type, an nginx that proxies /api to its project's API, passing on the
# X-Forwarded-For it received). Same component names in both projects.
#
# It proves: a project cannot resolve or reach another's containers, by bare name or
# alias, even while its own API is stopped; the API sees the server-rendered app
# calling from one of the app's fixed addresses, which its trusted list holds, with
# the visitor's address passed on; a slow release takes over with no failed or slow
# request; a release that fails its health or smoke check never takes a request.

section "end to end with plain images (local Docker)"

PLAIN_REGISTRY_IMAGE='registry:3@sha256:ddf754342cfc8acc51a56d5d0ab6af06826461864460636d8bd5c546dab2a7b8'
PLAIN_NGINX_IMAGE='nginx:alpine@sha256:df221db836e1754089190208cee7eeda94f233197056426eda74a43ab1abeac2'
PLAIN_CURL_IMAGE="$(grep -E "^CURL_IMAGE=" "$REPO/bin/katap" | cut -d"'" -f2)"
PLAIN_REG='localhost:5056'
export EDGE_HTTP_PORT=18080 EDGE_HTTPS_PORT=18443
PLAIN_CADDY_IP="$(grep '^CADDY_IP=' "$REPO/edge/edge.env" | cut -d= -f2)"

plain_teardown() {
    [ "${E2E_KEEP:-}" != 1 ] || { echo "  (E2E_KEEP=1: leaving the plain e2e resources running; KATAP=$K)"; return 0; }
    local project
    docker rm -f katap-plain-probe katap-plain-cfcaddy >/dev/null 2>&1 || true
    for project in isoa isob svc; do
        docker compose -p "$project" down --volumes --remove-orphans >/dev/null 2>&1 || true
    done
    docker compose -p katap-edge down --volumes >/dev/null 2>&1 || true
    docker network rm katap-p-isoa katap-p-isob katap-p-svc >/dev/null 2>&1 || true
    docker rm -f katap-plain-registry >/dev/null 2>&1 || true
}

# A request from inside container <id>'s own network namespace: what that container
# itself can resolve and reach. Prints curl's output; returns curl's exit code
# (6: the name does not exist there).
from_container() {
    local id="$1"
    shift
    docker run --rm --network "container:$id" "$PLAIN_CURL_IMAGE" -sS --max-time 5 "$@"
}
cannot_resolve_from() {
    local status=0 out
    out="$(from_container "$1" -o /dev/null -w '%{remote_ip}' "http://$2/" 2>&1)" || status=$?
    [ "$status" = 6 ] && return 0
    # Docker's DNS forwards a name it does not hold to the host's resolver; on a
    # host whose resolver a container cannot reach, the lookup times out rather
    # than failing fast. Either way the name has no address: curl says
    # "Resolving timed out" only before it has one.
    [ "$status" = 28 ] && [[ "$out" == *"Resolving timed out"* ]] && return 0
    echo "$2 from $1: curl exit $status, not 6 (could not resolve): $out"
    return 1
}
# The one running served container of <project>/<component>.
served_id() { docker ps -q --filter "label=com.docker.compose.project=$1" --filter "label=com.docker.compose.service=$2" | head -n 1; }
# A request to the edge for <host><path>, as a visitor: from the edge's own network.
via_edge() {
    docker run --rm --network katap-edge "$PLAIN_CURL_IMAGE" -sSk --max-time 10 \
        --resolve "$1:443:$PLAIN_CADDY_IP" "https://$1${2:-/}"
}

e2e_plain() {
    if docker ps -aq --filter label=com.docker.compose.project=katap-edge | grep -q .; then
        local id foreign=false
        for id in $(docker ps -aq --filter label=com.docker.compose.project=katap-edge); do
            docker inspect --format '{{json .HostConfig.PortBindings}}' "$id" | grep -qF "\"HostPort\":\"$EDGE_HTTPS_PORT\"" || foreign=true
        done
        [ "$foreign" = false ] || { not_ok "plain end to end" "this Docker runs a katap-edge the suite did not start; stop it first"; return; }
    fi
    plain_teardown
    docker run -d --name katap-plain-registry -p 5056:5000 "$PLAIN_REGISTRY_IMAGE" >/dev/null

    # --- Images -----------------------------------------------------------------
    local dir="$WORK/plain-images"
    mkdir -p "$dir/api" "$dir/ssr"
    # The API: answers with what it saw. DELAY holds its start (a slow release);
    # STATUS and BODY make a release that fails its health or its smoke check.
    cat > "$dir/api/default.conf.template" <<'EOF'
server {
    listen 80;
    location / {
        default_type text/plain;
        return ${STATUS} "peer=$remote_addr xff=$http_x_forwarded_for cf=$http_cf_connecting_ip marker=${MARKER} ${BODY}\n";
    }
}
EOF
    cat > "$dir/api/Dockerfile" <<EOF
FROM $PLAIN_NGINX_IMAGE
ARG MARKER=v1
ARG DELAY=0
ARG STATUS=200
ARG BODY=ready
ENV MARKER=\$MARKER DELAY=\$DELAY STATUS=\$STATUS BODY=\$BODY NGINX_ENVSUBST_FILTER=^(MARKER|STATUS|BODY)\$
COPY default.conf.template /etc/nginx/templates/default.conf.template
CMD ["sh", "-c", "sleep \$DELAY; exec /docker-entrypoint.sh nginx -g 'daemon off;'"]
EOF
    # The server-rendered app: /api goes to its project's API by the documented
    # name, resolved at request time, passing on X-Forwarded-For unchanged.
    cat > "$dir/ssr/default.conf.template" <<'EOF'
server {
    listen 3000;
    resolver 127.0.0.11 valid=1s ipv6=off;
    set $api http://${API_HOST};
    location /api {
        proxy_pass $api;
        proxy_set_header X-Forwarded-For $http_x_forwarded_for;
    }
    location / {
        default_type text/plain;
        return 200 "ssr\n";
    }
}
EOF
    cat > "$dir/ssr/Dockerfile" <<EOF
FROM $PLAIN_NGINX_IMAGE
ENV NGINX_ENVSUBST_FILTER=^API_HOST\$
COPY default.conf.template /etc/nginx/templates/default.conf.template
EOF
    publish() {
        local tag="$1"
        shift
        # One image may be in several repositories here: the digest of this one.
        docker build -q "$@" -t "$tag" >/dev/null && docker push --quiet "$tag" >/dev/null \
            && docker image inspect --format '{{range .RepoDigests}}{{println .}}{{end}}' "$tag" | grep -m1 "^${tag%:*}@"
    }
    declare -A ref=()
    local project
    for project in isoa isob; do
        ref[$project-api-v1]="$(publish "$PLAIN_REG/katap-plain/$project-api:v1" --build-arg MARKER="$project-v1" "$dir/api")"
        ref[$project-web]="$(publish "$PLAIN_REG/katap-plain/$project-web:v1" "$dir/ssr")"
    done
    ref[isoa-api-slow]="$(publish "$PLAIN_REG/katap-plain/isoa-api:slow" --build-arg MARKER=isoa-v2 --build-arg DELAY=40 "$dir/api")"
    ref[isoa-api-unhealthy]="$(publish "$PLAIN_REG/katap-plain/isoa-api:unhealthy" --build-arg MARKER=broken-health --build-arg STATUS=500 "$dir/api")"
    ref[isoa-api-nosmoke]="$(publish "$PLAIN_REG/katap-plain/isoa-api:nosmoke" --build-arg MARKER=broken-smoke --build-arg BODY=not-it "$dir/api")"
    check "every plain release is a registry digest" bash -c "for r in ${ref[*]}; do [[ \$r =~ @sha256:[0-9a-f]{64}\$ ]] || exit 1; done"

    # --- Two projects with the same component names ---------------------------------
    K="$(new_katap)"
    mkdir -p "$K/srv/edge"
    echo TLS_MODE=internal > "$K/srv/edge/edge.env"
    jq -n --arg reg "$PLAIN_REG/katap-plain" '{host: "127.0.0.1", projects: (
        ["isoa", "isob"] | map({key: ., value: {
            api: {type: "spa", repo: "katap-plain/\(.)-api", image: "\($reg)/\(.)-api", domains: ["api.\(.).test"]},
            web: {type: "node-ssr", repo: "katap-plain/\(.)-web", image: "\($reg)/\(.)-web", domains: ["\(.).test"]}
        }}) | from_entries)}' > "$K/srv/katap.json"
    check "katap apply defines both projects" katap apply --yes
    for project in isoa isob; do
        echo "API_HOST=$project-api:80" >> "$K/srv/secrets/$project/web.env"
        # The API answers its smoke check with "ready"; health is checked every 2s
        # (the compose file is the operator's to tune).
        sed -i 's|^smoke_body=.*|smoke_body=ready|' "$K/srv/projects/$project/api.conf"
        sed -i -e 's|      interval: 30s|      interval: 2s|' -e 's|      start_period: 10s|      start_period: 45s|' "$K/srv/projects/$project/api.yml"
        # The server-rendered app here is an nginx, which needs nginx's capabilities
        # back; a Node server needs none (the operator's file says what its image needs).
        sed -i 's|^    cap_drop: \[ALL\]$|    cap_drop: [ALL]\n    cap_add: [CHOWN, SETUID, SETGID]|' "$K/srv/projects/$project/web.yml"
    done
    check "katap edge up" katap edge up
    local deployed=true
    for project in isoa isob; do
        katap deploy "$project" api "${ref[$project-api-v1]}" >"$WORK/plain-deploy.log" 2>&1 || { deployed=false; not_ok "deploy $project/api" "$(tail -n 30 "$WORK/plain-deploy.log")"; }
        katap deploy "$project" web "${ref[$project-web]}" >"$WORK/plain-deploy.log" 2>&1 || { deployed=false; not_ok "deploy $project/web" "$(tail -n 30 "$WORK/plain-deploy.log")"; }
    done
    [ "$deployed" = true ] || { plain_teardown; return; }
    ok "deploy an API and a server-rendered app in each of two projects"

    local a_api b_api b_web
    a_api="$(served_id isoa api)"
    b_api="$(served_id isob api)"; b_web="$(served_id isob web)"
    check "each project's server-rendered app reaches its own API by the documented name" \
        bash -c "from_container() { docker run --rm --network container:\$1 '$PLAIN_CURL_IMAGE' -sS --max-time 5 \"\${@:2}\"; }; from_container '$b_web' http://isob-api/ | grep -q 'marker=isob-v1'"
    check "…and cannot resolve the other project's API, by its alias or by the bare service name's alias" \
        bash -c "$(declare -f from_container cannot_resolve_from); PLAIN_CURL_IMAGE='$PLAIN_CURL_IMAGE'; cannot_resolve_from '$b_web' isoa-api && cannot_resolve_from '$b_web' isoa-web && cannot_resolve_from '$a_api' isob-api && cannot_resolve_from '$a_api' isob-web"
    check "…nor any of the other project's containers by name" \
        bash -c "$(declare -f from_container cannot_resolve_from); PLAIN_CURL_IMAGE='$PLAIN_CURL_IMAGE'; cannot_resolve_from '$b_web' isoa-api-1 && cannot_resolve_from '$b_web' isoa-web-1"
    check "a bare 'api' from inside isob is isob's own API" \
        bash -c "docker run --rm --network container:$b_web '$PLAIN_CURL_IMAGE' -sS --max-time 5 http://api/ | grep -q 'marker=isob-v1'"
    docker stop "$b_api" >/dev/null
    check "with isob's API stopped, its names resolve to nothing in isob, never to isoa's API" \
        bash -c "$(declare -f from_container cannot_resolve_from); PLAIN_CURL_IMAGE='$PLAIN_CURL_IMAGE'; cannot_resolve_from '$b_web' isob-api && cannot_resolve_from '$b_web' api"
    docker start "$b_api" >/dev/null
    katap redeploy isob api >/dev/null 2>&1 || true
    b_api="$(served_id isob api)"
    check "a project network holds the edge, and that project's own served containers, only" \
        bash -c "names=\$(docker network inspect -f '{{range .Containers}}{{.Name}} {{end}}' katap-p-isob); for n in \$names; do case \$n in katap-edge-caddy-1|isob-api-*|isob-web-*) ;; *) echo \"unexpected: \$n\"; exit 1 ;; esac; done"
    check "no data or one-off container of either project is on a project network" \
        bash -c "! docker network inspect -f '{{range .Containers}}{{.Name}} {{end}}' katap-p-isoa katap-p-isob | grep -qE -- '-(db|redis|migrate)'"

    # --- The client address, through the edge and through the server-rendered app --
    local isoa_net isob_net both direct via_ssr peer
    isoa_net="$(jq -r '.projects.isoa.subnet' "$K/srv/state/networks.json")"; isoa_net="${isoa_net%.0/24}"
    isob_net="$(jq -r '.projects.isob.subnet' "$K/srv/state/networks.json")"; isob_net="${isob_net%.0/24}"
    # One visitor (one container, one address) asking the API directly and through
    # the server-rendered app.
    both="$(docker run --rm --network katap-edge --entrypoint sh "$PLAIN_CURL_IMAGE" -c "
        curl -sSk --max-time 10 --resolve api.isoa.test:443:$PLAIN_CADDY_IP https://api.isoa.test/
        curl -sSk --max-time 10 --resolve isob.test:443:$PLAIN_CADDY_IP https://isob.test/api")"
    direct="$(sed -n 1p <<<"$both")"
    via_ssr="$(sed -n 2p <<<"$both")"
    check "the edge reaches the API from its fixed address on the project network (.2), passing the visitor's address" \
        bash -c "grep -qE '^peer=$isoa_net\.2 xff=[0-9.]+ cf= marker=isoa-v1' <<<'$direct'"
    peer="$(sed -E 's/^peer=([0-9.]+) .*/\1/' <<<"$via_ssr")"
    check "the API sees the server-rendered app call from one of its two fixed addresses" \
        bash -c "[ '$peer' = $isob_net.10 ] || [ '$peer' = $isob_net.11 ]"
    check "…which the project's trusted list holds, with the edge's" \
        bash -c "[[ ',$(jq -r '.projects.isob.slots.web | join(",")' "$K/srv/state/networks.json")', == *',$peer,'* ]]"
    check "…and the visitor's own address passed on unchanged (the address the edge saw)" \
        bash -c "[ \"\$(sed -E 's/.* xff=([0-9.]+) .*/\1/' <<<'$via_ssr')\" = \"\$(sed -E 's/.* xff=([0-9.]+) .*/\1/' <<<'$direct')\" ]"

    # --- No downtime: a slow release, and two that fail -------------------------------
    plain_probe_start() {
        docker rm -f katap-plain-probe >/dev/null 2>&1 || true
        docker run -d --name katap-plain-probe --network katap-edge --entrypoint sh "$PLAIN_CURL_IMAGE" -c "
            while :; do
                curl -sk --max-time 20 --resolve api.isoa.test:443:$PLAIN_CADDY_IP -o /tmp/body -w '%{http_code} %{time_total} ' https://api.isoa.test/ || printf 'ERR 0 '
                sed -E 's/.*marker=([^ ]+).*/\1/' /tmp/body 2>/dev/null || echo none
                sleep 0.2
            done" >/dev/null
        # Synchronised on answers, not on time: the probe is answering before the deploy.
        local _
        for _ in $(seq 1 50); do
            [ "$(docker logs katap-plain-probe 2>/dev/null | grep -c '^200 ')" -ge 3 ] && return 0
            sleep 0.2
        done
        return 1
    }
    plain_probe_stop() { docker logs katap-plain-probe 2>/dev/null > "$1"; docker rm -f katap-plain-probe >/dev/null 2>&1 || true; }

    plain_probe_start
    local slow_rc
    katap deploy isoa api "${ref[isoa-api-slow]}" >"$WORK/plain-slow.log" 2>&1 && slow_rc=0 || slow_rc=$?
    sleep 2
    plain_probe_stop "$WORK/probe-slow.log"
    check "a release that takes 40s to start (past the edge's 30s retry) deploys" bash -c "[ $slow_rc = 0 ] || { tail -n 20 '$WORK/plain-slow.log'; exit 1; }"
    check "…every request during the deploy answered 200, by the release before it or by it" \
        bash -c "[ \"\$(wc -l < '$WORK/probe-slow.log')\" -ge 50 ] && ! grep -vE '^200 [0-9.]+ isoa-v(1|2)\$' '$WORK/probe-slow.log'"
    check "…none waited a second or more: nothing was held for a gap" \
        bash -c "! awk '\$2 >= 1.0 { print; found = 1 } END { exit !found }' '$WORK/probe-slow.log'"
    check "…and the new release serves at the end" bash -c "tail -n 1 '$WORK/probe-slow.log' | grep -q 'isoa-v2\$'"

    local variant variant_rc
    for variant in unhealthy nosmoke; do
        plain_probe_start
        env SMOKE_ATTEMPTS=3 SMOKE_INTERVAL_SECONDS=1 KATAP_SRV="$K/srv" KATAP_SETTINGS="$K/katap.env" \
            "$K/bin/katap" deploy isoa api "${ref[isoa-api-$variant]}" >"$WORK/plain-$variant.log" 2>&1 && variant_rc=0 || variant_rc=$?
        sleep 1
        plain_probe_stop "$WORK/probe-$variant.log"
        check "a release that fails its $([ "$variant" = unhealthy ] && echo health || echo smoke) check is refused" \
            bash -c "[ $variant_rc != 0 ] && grep -qF 'failed before it took over' '$WORK/plain-$variant.log'"
        check "…and never took a single request: every answer came from the release serving" \
            bash -c "[ \"\$(wc -l < '$WORK/probe-$variant.log')\" -ge 5 ] && ! grep -vE '^200 [0-9.]+ isoa-v2\$' '$WORK/probe-$variant.log'"
    done
    check "…and left exactly one served container, the one serving" \
        bash -c "[ \"\$(docker ps -q --filter label=com.docker.compose.project=isoa --filter label=com.docker.compose.service=api | wc -l)\" = 1 ]"

    # --- Cloudflare mode's client address, with a real Caddy ---------------------------
    # A second Caddy with this Caddyfile in Cloudflare mode, on the edge's network and
    # isoa's, and a stand-in for the tunnel's connector at CLOUDFLARED_IP.
    local cf_ip caddy_image
    cf_ip="$(grep '^CLOUDFLARED_IP=' "$REPO/edge/edge.env" | cut -d= -f2)"
    caddy_image="$(grep -E '^\s*image: caddy' "$REPO/edge/compose.yml" | awk '{print $2}')"
    echo TLS_MODE=cloudflare > "$K/srv/edge/edge.env"
    KATAP_DOCKER=true katap edge reload >/dev/null 2>&1 || true
    docker rm -f katap-plain-cfcaddy >/dev/null 2>&1 || true
    docker run -d --name katap-plain-cfcaddy --network katap-edge -e TLS_MODE=cloudflare -e CLOUDFLARED_IP="$cf_ip" \
        -v "$K/edge/Caddyfile:/etc/caddy/Caddyfile:ro" -v "$K/edge/modes:/etc/caddy/modes:ro" \
        -v "$K/srv/projects:/etc/caddy/projects:ro" -v "$K/srv/state/edge/sites:/etc/caddy/sites:ro" "$caddy_image" >/dev/null
    docker network connect katap-p-isoa katap-plain-cfcaddy
    sleep 2
    local from_tunnel from_other
    from_tunnel="$(docker run --rm --network katap-edge --ip "$cf_ip" "$PLAIN_CURL_IMAGE" -sS --max-time 10 \
        -H 'Host: api.isoa.test' -H 'X-Forwarded-For: 1.2.3.4' -H 'CF-Connecting-IP: 5.6.7.8' http://katap-plain-cfcaddy/ 2>&1)" || true
    from_other="$(docker run --rm --network katap-edge "$PLAIN_CURL_IMAGE" -sS --max-time 10 \
        -H 'Host: api.isoa.test' -H 'X-Forwarded-For: 1.2.3.4' -H 'CF-Connecting-IP: 5.6.7.8' http://katap-plain-cfcaddy/ 2>&1)" || true
    check "Cloudflare mode: from the tunnel's connector, the API gets exactly CF-Connecting-IP as X-Forwarded-For, and as CF-Connecting-IP (what the client sent is dropped)" \
        bash -c "grep -qE ' xff=5\.6\.7\.8 cf=5\.6\.7\.8 marker=' <<<\"\$1\"" _ "$from_tunnel"
    check "…and any other peer is turned away, never reaching an application with a header it sent" \
        bash -c "! grep -q 'marker=' <<<\"\$1\"" _ "$from_other"
    local from_project
    from_project="$(docker run --rm --network katap-p-isoa "$PLAIN_CURL_IMAGE" -sS --max-time 10 \
        -H 'Host: api.isob.test' -H 'CF-IPCountry: XX' -H 'CF-Connecting-IP: 5.6.7.8' http://katap-plain-cfcaddy/ 2>&1)" || true
    check "…a container on a project network included, asking for another project's site" \
        bash -c "! grep -q 'marker=' <<<\"\$1\"" _ "$from_project"
    docker rm -f katap-plain-cfcaddy >/dev/null 2>&1 || true
    rm -f "$K/srv/edge/edge.env"
    KATAP_DOCKER=true katap edge reload >/dev/null 2>&1 || true

    e2e_plain_service

    plain_teardown
}

# A service of your own, from katap.json alone: an nginx with psql in it, its
# migration, PostgreSQL named orders owned by orders_owner, Redis, and a backup
# and restore of that database.
e2e_plain_service() {
    local dir="$WORK/plain-images/svc" ref
    mkdir -p "$dir"
    printf '%s\n' 'server {' '    listen 8080;' \
        '    location /healthz { default_type text/plain; return 200 "up\n"; }' \
        '    location /ready { default_type text/plain; return 200 "ok\n"; }' '}' > "$dir/default.conf"
    printf 'FROM %s\nRUN apk add --no-cache postgresql-client\nCOPY default.conf /etc/nginx/conf.d/default.conf\n' "$PLAIN_NGINX_IMAGE" > "$dir/Dockerfile"
    ref="$(docker build -q -t "$PLAIN_REG/katap-plain/svc-api:v1" "$dir" >/dev/null && docker push --quiet "$PLAIN_REG/katap-plain/svc-api:v1" >/dev/null \
        && docker image inspect --format '{{range .RepoDigests}}{{println .}}{{end}}' "$PLAIN_REG/katap-plain/svc-api:v1" | grep -m1 "^$PLAIN_REG/katap-plain/svc-api@")"
    jq --arg image "$PLAIN_REG/katap-plain/svc-api" '.projects.svc = {api: {
        type: "service", repo: "katap-plain/svc-api", image: $image, domains: ["api.svc.test"], port: 8080,
        health: {path: "/healthz"}, smoke: {path: "/ready", body: "ok"},
        migrate: ["sh", "-c", "psql \"$DATABASE_URL\" -v ON_ERROR_STOP=1 -c \"CREATE TABLE IF NOT EXISTS migrated (note text)\""],
        postgres: {name: "orders", user: "orders_owner"}, redis: true, trustedProxiesEnv: "TRUSTED_PROXIES"}}' \
        "$K/srv/katap.json" > "$K/srv/katap.json.new" && mv "$K/srv/katap.json.new" "$K/srv/katap.json"
    check "a service of your own is defined by katap.json alone" katap apply --yes
    # nginx needs its own capabilities back: the operator's file says so, merged
    # over the generated one.
    printf 'services:\n  api:\n    cap_add: [CHOWN, SETUID, SETGID]\n' > "$K/srv/projects/svc/api.yml"
    local out
    if out="$(katap deploy svc api "$ref" 2>&1)"; then
        ok "it deploys: its PostgreSQL and Redis start hardened, its migration runs, its health and smoke checks pass"
    else
        not_ok "it deploys: its PostgreSQL and Redis start hardened, its migration runs, its health and smoke checks pass" "$(tail -n 30 <<<"$out")"
        return
    fi
    psql_svc() { docker compose -p svc exec -T api-db psql -X -q -t -A -U postgres -d orders -c "$1"; }
    check "…its migration created its table, in the database orders, owned by orders_owner" \
        test "$(psql_svc "SELECT tableowner FROM pg_tables WHERE tablename = 'migrated'")" = orders_owner
    check "…it is served through the edge" \
        bash -c "docker run --rm --network katap-edge '$PLAIN_CURL_IMAGE' -sSk --max-time 10 --resolve api.svc.test:443:$PLAIN_CADDY_IP https://api.svc.test/ready | grep -qx ok"
    check "…and the key it named holds its trusted proxies" grep -qE '^TRUSTED_PROXIES=10\.[0-9.]+\.2$' "$K/srv/secrets/svc/api.env"
    psql_svc "INSERT INTO migrated VALUES ('before the dump')" >/dev/null
    katap backup svc >/dev/null 2>&1 || true
    local dump
    dump="$(find "$K/srv/backups/svc" -name 'api-*-scheduled.dump' | head -n 1)"
    check "a backup dumps the database orders" test -s "$dump"
    psql_svc "DELETE FROM migrated" >/dev/null
    if out="$(katap restore svc api "$dump" --confirm svc 2>&1)"; then ok "a restore of it succeeds"; else not_ok "a restore of it succeeds" "$(tail -n 20 <<<"$out")"; fi
    check "…the row is back, in orders" test "$(psql_svc "SELECT note FROM migrated")" = 'before the dump'
    check "…still owned by orders_owner" test "$(psql_svc "SELECT tableowner FROM pg_tables WHERE tablename = 'migrated'")" = orders_owner
    check "…and the service serves again, exactly one copy" \
        test "$(docker ps -q --filter label=com.docker.compose.project=svc --filter label=com.docker.compose.service=api | wc -l)" = 1
}

e2e_plain
