*** Settings ***
Documentation    Proxy-mode coverage: the server keeps TLS (required for gRPC),
...              can disable basic auth, and the agent connects without a
...              pinned fingerprint when the proxy CA is trusted.
Library    OperatingSystem
Library    Process
Library    String

*** Variables ***
${SERVER_IMAGE}    %{SERVER_IMAGE=kopia-server-under-test:local}
${AGENT_IMAGE}     %{AGENT_IMAGE=kopia-agent-under-test:local}
${CADDY_IMAGE}     %{CADDY_IMAGE=lucaslorentz/caddy-docker-proxy:2.13.1-alpine}
${TIMEOUT}         60s
${RETRY}           1s
${CERT_DIR}        /tmp/kopia-proxy-test-certs
${REPO_VOL}        kopia-proxy-test-repo
${CADDY_DATA}      kopia-proxy-test-caddy-data
${NET}             kopia-proxy-test-net
${CADDY_SITE}      kopia-proxy-test.apps.test
${LBL_CADDY_SITE}          caddy=kopia-proxy-test.apps.test
${LBL_CADDY_TLS}           caddy.tls=internal
${LBL_CADDY_RP}            caddy.reverse_proxy=https://{{upstreams 51515}}
${LBL_CADDY_TRANSPORT}     caddy.reverse_proxy.transport=http
${LBL_CADDY_INSECURE}      caddy.reverse_proxy.transport.tls_insecure_skip_verify=
${E_REPO_PW}       KOPIA_REPOSITORY_PASSWORD=testrepo
${E_CLIENT_USER}   KOPIA_CLIENT_USER=root
${E_CLIENT_HOST}   KOPIA_CLIENT_HOST=test-cluster
${E_CLIENT_PW}     KOPIA_CLIENT_PASSWORD=testclient
${E_SERVER_USER}   KOPIA_SERVER_USER=admin
${E_SERVER_PW}     KOPIA_SERVER_PASSWORD=testadmin
${E_BASIC_OFF}     KOPIA_DISABLE_BASIC_AUTH=true
${E_DOCKER_HOST}   DOCKER_HOST=unix:///tmp/docker.sock
${E_SERVER_URL}    KOPIA_SERVER_URL=https://kopia-proxy-server:51515
${E_SERVER_URL_CADDY}    KOPIA_SERVER_URL=https://kopia-proxy-test.apps.test:443
${E_SSL_CERT}      SSL_CERT_FILE=/etc/ssl/certs/proxy-ca.crt
${E_SSL_CERT_CADDY}    SSL_CERT_FILE=/caddy-data/caddy/pki/authorities/local/root.crt


*** Test Cases ***
Server Keeps TLS With Basic Auth
    [Documentation]    Default: HTTPS served with cert/fingerprint, basic auth
    ...                enforced (401 without credentials, 200 with them).
    ${name}=    Set Variable    kopia-proxy-tls
    Start Server Container    ${name}
    Wait Until Keyword Succeeds    ${TIMEOUT}    ${RETRY}
    ...    Server Responds    ${name}    401
    Server Responds    ${name}    200    -u    admin:testadmin
    Run And Check    docker    exec    ${name}    test    -f    /repo/certs/fingerprint
    [Teardown]    Remove Container    ${name}

Server Can Disable Basic Auth
    [Documentation]    KOPIA_DISABLE_BASIC_AUTH=true leaves TLS on but allows
    ...                unauthenticated requests (expect trusted proxy/SSO).
    ${name}=    Set Variable    kopia-proxy-open
    Start Server Container    ${name}    -e    ${E_BASIC_OFF}
    Wait Until Keyword Succeeds    ${TIMEOUT}    ${RETRY}
    ...    Server Responds    ${name}    200
    [Teardown]    Remove Container    ${name}

Agent Connection With Basic Auth Disabled Panics Server
    [Documentation]    Confirms the known kopia 0.22.1 bug: --without-password
    ...                leaves the gRPC authenticator nil, so the agent's
    ...                gRPC Session panics the server. Replace with an
    ...                agent-connect/snapshot test once upstream fixes it.
    Run Process    docker    volume    rm    -f    ${REPO_VOL}
    Run Process    docker    network    rm    ${NET}
    Run And Check    docker    network    create    ${NET}
    Start Server Container    kopia-proxy-noauth-server
    ...    --network    ${NET}
    ...    -v    ${REPO_VOL}:/repo
    ...    -e    ${E_BASIC_OFF}
    Wait Until Keyword Succeeds    ${TIMEOUT}    ${RETRY}
    ...    Run And Check    docker    exec    kopia-proxy-noauth-server
    ...    test    -f    /repo/certs/fingerprint
    ${r}=    Run Process    docker    exec    kopia-proxy-noauth-server
    ...    cat    /repo/certs/fingerprint
    Should Be Equal As Integers    ${r.rc}    0    msg=${r.stderr}
    ${fp}=    Strip String    ${r.stdout}
    Start Agent With Fingerprint
    ...    kopia-proxy-noauth-agent
    ...    https://kopia-proxy-noauth-server:51515
    ...    ${fp}
    Wait Until Keyword Succeeds    ${TIMEOUT}    ${RETRY}
    ...    Container Log Should Contain    kopia-proxy-noauth-server
    ...    panic: runtime error: invalid memory address or nil pointer dereference
    Container Log Should Contain    kopia-proxy-noauth-server
    ...    (*Server).authenticateGRPCSession
    [Teardown]    Cleanup Noauth Test

Agent Connects Without Fingerprint Using Trusted CA
    [Documentation]    A CA-signed server cert (as a TLS-terminating proxy
    ...                presents) is accepted when KOPIA_SERVER_FINGERPRINT is
    ...                unset and the CA is trusted via SSL_CERT_FILE.
    [Setup]    Prepare CA Signed Server Cert
    Start Tls Test Server
    Start Agent Without Fingerprint
    Wait Until Keyword Succeeds    ${TIMEOUT}    ${RETRY}
    ...    Container Log Should Contain    kopia-proxy-agent    [agent] connected
    [Teardown]    Cleanup Tls Test

Agent Connects Through Caddy Proxy Including Grpc
    [Documentation]    Caddy must terminate public TLS and speak HTTPS/HTTP2
    ...                to kopia: a plain HTTP upstream has no h2c, so the
    ...                gRPC Session hangs. Proves the agent's gRPC connection
    ...                works through caddy-docker-proxy with the labels used
    ...                in docker-compose.yml.
    Run Process    docker    volume    rm    -f    ${CADDY_DATA}
    Run Process    docker    volume    rm    -f    ${REPO_VOL}
    Run Process    docker    network    rm    ${NET}
    Run And Check    docker    network    create    ${NET}
    Start Server Container    kopia-proxy-caddy-server
    ...    --network    ${NET}
    ...    -v    ${REPO_VOL}:/repo
    ...    --label    ${LBL_CADDY_SITE}
    ...    --label    ${LBL_CADDY_TLS}
    ...    --label    ${LBL_CADDY_RP}
    ...    --label    ${LBL_CADDY_TRANSPORT}
    ...    --label    ${LBL_CADDY_INSECURE}
    Wait Until Keyword Succeeds    ${TIMEOUT}    ${RETRY}
    ...    Run And Check    docker    exec    kopia-proxy-caddy-server
    ...    test    -f    /repo/certs/fingerprint
    Start Caddy Proxy
    Wait Until Keyword Succeeds    ${TIMEOUT}    ${RETRY}
    ...    Container File Should Exist    kopia-proxy-caddy
    ...    /data/caddy/pki/authorities/local/root.crt
    Start Agent Through Caddy
    Wait Until Keyword Succeeds    ${TIMEOUT}    ${RETRY}
    ...    Container Log Should Contain    kopia-proxy-caddy-agent    [agent] connected
    [Teardown]    Cleanup Caddy Test


*** Keywords ***
Start Server Container
    [Arguments]    ${name}    @{extra_args}
    ${r}=    Run Process    docker    run    -d    --name    ${name}
    ...    -e    ${E_REPO_PW}
    ...    -e    ${E_CLIENT_USER}
    ...    -e    ${E_CLIENT_HOST}
    ...    -e    ${E_CLIENT_PW}
    ...    -e    ${E_SERVER_USER}
    ...    -e    ${E_SERVER_PW}
    ...    @{extra_args}
    ...    ${SERVER_IMAGE}
    Should Be Equal As Integers    ${r.rc}    0    msg=${r.stderr}

Server Responds
    [Arguments]    ${name}    ${expected}    @{curl_args}
    ${r}=    Run Process    docker    exec    ${name}    curl    -sk
    ...    -o    /dev/null    -w    \%{http_code}    @{curl_args}
    ...    https://127.0.0.1:51515/
    Should Be Equal As Integers    ${r.rc}    0    msg=${r.stderr}
    Should Be Equal    ${r.stdout}    ${expected}

Container Log Should Contain
    [Arguments]    ${name}    ${text}
    ${r}=    Run Process    docker    logs    ${name}
    Should Be Equal As Integers    ${r.rc}    0    msg=${r.stderr}
    Should Contain    ${r.stdout}${r.stderr}    ${text}

Run And Check
    [Arguments]    @{cmd}
    ${r}=    Run Process    @{cmd}
    Should Be Equal As Integers    ${r.rc}    0    msg=${r.stderr}

Remove Container
    [Arguments]    ${name}
    Run Process    docker    rm    -f    ${name}

Prepare CA Signed Server Cert
    Remove Directory    ${CERT_DIR}    recursive=True
    Create Directory    ${CERT_DIR}
    ${ext}=    Catenate    SEPARATOR=\n
    ...    subjectAltName=DNS:kopia-proxy-server
    ...    basicConstraints=CA:FALSE
    ...    keyUsage=digitalSignature,keyEncipherment
    ...    extendedKeyUsage=serverAuth
    Create File    ${CERT_DIR}/ext.cnf    ${ext}
    ${gen}=    Catenate    SEPARATOR=\n
    ...    set -e
    ...    openssl req -x509 -newkey rsa:2048 -nodes -keyout /tls/ca.key -out /tls/ca.crt -days 2 -subj /CN=TestProxyCA >/dev/null 2>&1
    ...    openssl req -newkey rsa:2048 -nodes -keyout /tls/leaf.key -out /tls/leaf.csr -subj /CN=kopia-proxy-server >/dev/null 2>&1
    ...    openssl x509 -req -in /tls/leaf.csr -CA /tls/ca.crt -CAkey /tls/ca.key -CAcreateserial -out /tls/leaf.crt -days 2 -extfile /tls/ext.cnf >/dev/null 2>&1
    Create File    ${CERT_DIR}/gen.sh    ${gen}
    Run And Check    docker    run    --rm    --entrypoint    sh
    ...    -v    ${CERT_DIR}:/tls    ${SERVER_IMAGE}    /tls/gen.sh
    Run Process    docker    volume    rm    -f    ${REPO_VOL}
    Run Process    docker    network    rm    ${NET}
    Run And Check    docker    network    create    ${NET}

Start Tls Test Server
    # First boot creates the repo; stop it, swap in the CA-signed cert/key
    # (the entrypoint reuses existing certs), then start on the test network.
    Start Server Container    kopia-proxy-seed    -v    ${REPO_VOL}:/repo
    Wait Until Keyword Succeeds    ${TIMEOUT}    ${RETRY}
    ...    Run And Check    docker    exec    kopia-proxy-seed
    ...    test    -f    /repo/certs/fingerprint
    Run Process    docker    rm    -f    kopia-proxy-seed
    Run And Check    docker    run    --rm    -v    ${REPO_VOL}:/repo
    ...    -v    ${CERT_DIR}:/tls:ro    --entrypoint    sh    ${SERVER_IMAGE}
    ...    -c    cp /tls/leaf.crt /repo/certs/kopia.cert && cp /tls/leaf.key /repo/certs/kopia.key
    Start Server Container    kopia-proxy-server
    ...    --network    ${NET}
    ...    -v    ${REPO_VOL}:/repo
    Wait Until Keyword Succeeds    ${TIMEOUT}    ${RETRY}
    ...    Run And Check    docker    exec    kopia-proxy-server
    ...    test    -f    /repo/certs/fingerprint

Start Agent Without Fingerprint
    ${r}=    Run Process    docker    run    -d    --name    kopia-proxy-agent
    ...    --network    ${NET}
    ...    --hostname    test-cluster
    ...    -v    /var/run/docker.sock:/tmp/docker.sock:rw
    ...    --tmpfs    /state
    ...    -e    ${E_DOCKER_HOST}
    ...    -e    ${E_SERVER_URL}
    ...    -e    ${E_CLIENT_PW}
    ...    -v    ${CERT_DIR}/ca.crt:/etc/ssl/certs/proxy-ca.crt:ro
    ...    -e    ${E_SSL_CERT}
    ...    ${AGENT_IMAGE}
    Should Be Equal As Integers    ${r.rc}    0    msg=${r.stderr}

Cleanup Tls Test
    Run Process    docker    rm    -f    kopia-proxy-agent
    Run Process    docker    rm    -f    kopia-proxy-server
    Run Process    docker    rm    -f    kopia-proxy-seed
    Run Process    docker    volume    rm    -f    ${REPO_VOL}
    Run Process    docker    network    rm    ${NET}
    Remove Directory    ${CERT_DIR}    recursive=True

Start Caddy Proxy
    ${r}=    Run Process    docker    run    -d    --name    kopia-proxy-caddy
    ...    --network    ${NET}
    ...    --network-alias    ${CADDY_SITE}
    ...    -v    /var/run/docker.sock:/var/run/docker.sock:ro
    ...    -v    ${CADDY_DATA}:/data
    ...    ${CADDY_IMAGE}
    Should Be Equal As Integers    ${r.rc}    0    msg=${r.stderr}

Container File Should Exist
    [Arguments]    ${name}    ${path}
    Run And Check    docker    exec    ${name}    test    -f    ${path}

Start Agent With Fingerprint
    [Arguments]    ${name}    ${url}    ${fp}    ${volume}=
    @{vol_args}=    Create List
    IF    $volume
        @{vol_args}=    Create List    -v    ${volume}:/mnt/${volume}:ro
    END
    ${env_url}=    Set Variable    KOPIA_SERVER_URL=${url}
    ${env_fp}=    Set Variable    KOPIA_SERVER_FINGERPRINT=${fp}
    ${r}=    Run Process    docker    run    -d    --name    ${name}
    ...    --network    ${NET}
    ...    --hostname    test-cluster
    ...    -v    /var/run/docker.sock:/tmp/docker.sock:rw
    ...    --tmpfs    /state
    ...    -e    ${E_DOCKER_HOST}
    ...    -e    ${env_url}
    ...    -e    ${env_fp}
    ...    -e    ${E_CLIENT_PW}
    ...    @{vol_args}
    ...    ${AGENT_IMAGE}
    Should Be Equal As Integers    ${r.rc}    0    msg=${r.stderr}

Start Agent Through Caddy
    ${r}=    Run Process    docker    run    -d    --name    kopia-proxy-caddy-agent
    ...    --network    ${NET}
    ...    --hostname    test-cluster
    ...    -v    /var/run/docker.sock:/tmp/docker.sock:rw
    ...    --tmpfs    /state
    ...    -e    ${E_DOCKER_HOST}
    ...    -e    ${E_SERVER_URL_CADDY}
    ...    -e    ${E_CLIENT_PW}
    ...    -v    ${CADDY_DATA}:/caddy-data:ro
    ...    -e    ${E_SSL_CERT_CADDY}
    ...    ${AGENT_IMAGE}
    Should Be Equal As Integers    ${r.rc}    0    msg=${r.stderr}

Cleanup Caddy Test
    Run Process    docker    rm    -f    kopia-proxy-caddy-agent
    Run Process    docker    rm    -f    kopia-proxy-caddy
    Run Process    docker    rm    -f    kopia-proxy-caddy-server
    Run Process    docker    volume    rm    -f    ${REPO_VOL}
    Run Process    docker    volume    rm    -f    ${CADDY_DATA}
    Run Process    docker    network    rm    ${NET}

Cleanup Noauth Test
    Run Process    docker    rm    -f    kopia-proxy-noauth-agent
    Run Process    docker    rm    -f    kopia-proxy-noauth-server
    Run Process    docker    volume    rm    -f    ${REPO_VOL}
    Run Process    docker    network    rm    ${NET}
