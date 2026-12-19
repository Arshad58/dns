#!/usr/bin/env bash
set -euo pipefail

# --- Configuration ---
USER_NAME="shuhari"
DOMAIN="shuhari.local"

ROOTCA_IP="192.168.100.51"
SUBCA_IP="192.168.100.52"
DEB3_IP="192.168.100.53"

# Key passphrases (override via environment variables if desired)
ROOTCA_PASS="${ROOTCA_PASS:-shuhari123}"
SUBCA_PASS="${SUBCA_PASS:-shuhari123}"

BASE_DIR="/home/${USER_NAME}"
CA_DIR="${BASE_DIR}/ca"
SUBCA_DIR="${BASE_DIR}/subca"
WEB_DIR="${BASE_DIR}/certs"

if [[ $EUID -eq 0 ]]; then
    echo "Error: Run this script as '${USER_NAME}' (without sudo). It uses sudo only where needed." >&2
    exit 1
fi

install_base_pkgs() {
    echo ">>> Installing openssl, tree, and vim..."
    sudo apt-get update -qq
    sudo apt-get install -y -qq openssl tree vim openssh-client
}

verify_host_and_dns() {
    echo ">>> Verifying hostname..."
    echo "hostname:    $(hostname)"
    echo "hostname -f: $(hostname -f || true)"
    echo "hostname -s: $(hostname -s || true)"
    echo "hostname -d: $(hostname -d || true)"

    if command -v nslookup >/dev/null 2>&1; then
        echo ">>> Quick DNS check..."
        nslookup "www.${DOMAIN}" >/dev/null && echo "DNS lookup for www.${DOMAIN}: OK"
    fi
}

write_rootca_cnf() {
    cat > "${CA_DIR}/rootca.cnf" <<EOF
[ ca ]
default_ca = CA_default

[ CA_default ]
dir               = ${CA_DIR}
certs             = \$dir/certs
crl_dir           = \$dir/crl
new_certs_dir     = \$dir/newcerts
database          = \$dir/index.txt
serial            = \$dir/serial
private_key       = \$dir/private/ca.key.pem
certificate       = \$dir/certs/ca.cert.pem
crlnumber         = \$dir/crlnumber
crl               = \$dir/crl/ca.crl.pem
crl_extensions    = crl_ext
default_crl_days  = 30
default_md        = sha256
name_opt          = ca_default
cert_opt          = ca_default
default_days      = 375
preserve          = no
policy            = policy_strict

[ policy_strict ]
countryName             = match
stateOrProvinceName     = match
organizationName        = match
organizationalUnitName  = optional
commonName              = supplied
emailAddress            = optional

[ req ]
default_bits        = 4096
distinguished_name  = req_distinguished_name
string_mask         = utf8only
default_md          = sha256
x509_extensions     = v3_ca

[ req_distinguished_name ]
countryName                     = Country Name (2 letter code)
stateOrProvinceName             = State or Province Name
localityName                    = Locality Name
0.organizationName              = Organization Name
organizationalUnitName          = Organizational Unit Name
commonName                      = Common Name
emailAddress                    = Email Address

[ v3_ca ]
subjectKeyIdentifier = hash
authorityKeyIdentifier = keyid:always,issuer
basicConstraints = critical, CA:true
keyUsage = critical, digitalSignature, cRLSign, keyCertSign

[ v3_intermediate_ca ]
subjectKeyIdentifier = hash
authorityKeyIdentifier = keyid:always,issuer
basicConstraints = critical, CA:true, pathlen:0
keyUsage = critical, digitalSignature, cRLSign, keyCertSign

[ crl_ext ]
authorityKeyIdentifier = keyid:always
EOF
}

write_subca_cnf() {
    local target_file="$1"
    cat > "${target_file}" <<EOF
[ ca ]
default_ca = CA_default

[ CA_default ]
dir               = ${SUBCA_DIR}
certs             = \$dir/certs
crl_dir           = \$dir/crl
new_certs_dir     = \$dir/newcerts
database          = \$dir/index.txt
serial            = \$dir/serial
private_key       = \$dir/private/subca.key.pem
certificate       = \$dir/certs/subca.cert.pem
crlnumber         = \$dir/crlnumber
crl               = \$dir/crl/subca.crl.pem
crl_extensions    = crl_ext
default_crl_days  = 30
default_md        = sha256
name_opt          = ca_default
cert_opt          = ca_default
default_days      = 375
preserve          = no
policy            = policy_loose

[ policy_loose ]
countryName             = optional
stateOrProvinceName     = optional
localityName            = optional
organizationName        = optional
organizationalUnitName  = optional
commonName              = supplied
emailAddress            = optional

[ req ]
default_bits        = 2048
distinguished_name  = req_distinguished_name
string_mask         = utf8only
default_md          = sha256

[ req_distinguished_name ]
countryName                     = Country Name (2 letter code)
stateOrProvinceName             = State or Province Name
localityName                    = Locality Name
0.organizationName              = Organization Name
organizationalUnitName          = Organizational Unit Name
commonName                      = Common Name
emailAddress                    = Email Address

[ server_cert ]
basicConstraints = CA:FALSE
nsCertType = server
nsComment = "OpenSSL Generated Server Certificate"
subjectKeyIdentifier = hash
authorityKeyIdentifier = keyid,issuer:always
keyUsage = critical, digitalSignature, keyEncipherment
extendedKeyUsage = serverAuth
subjectAltName = @alt_names

[ alt_names ]
DNS.1 = www.${DOMAIN}
DNS.2 = deb3.${DOMAIN}
IP.1  = ${DEB3_IP}

[ crl_ext ]
authorityKeyIdentifier = keyid:always
EOF
}

cmd_rootca_init() {
    install_base_pkgs
    verify_host_and_dns

    echo ">>> Creating Root CA directory structure and database..."
    mkdir -p "${CA_DIR}"/{certs,crl,newcerts,private,subca/csr,subca/certs}
    chmod 700 "${CA_DIR}/private"
    cd "${CA_DIR}"
    : > index.txt
    : > index.txt.attr
    echo 1000 > serial
    echo 1000 > crlnumber

    write_rootca_cnf

    echo ">>> Generating Root CA 4096-bit encrypted private key..."
    rm -f private/ca.key.pem
    openssl genrsa -aes256 -passout "pass:${ROOTCA_PASS}" -out private/ca.key.pem 4096
    chmod 400 private/ca.key.pem

    echo ">>> Generating self-signed Root CA certificate (20 years)..."
    openssl req -config rootca.cnf \
        -key private/ca.key.pem \
        -passin "pass:${ROOTCA_PASS}" \
        -new -x509 -days 7300 -sha256 -extensions v3_ca \
        -subj "/C=IN/ST=MH/L=Pune/O=ShuHaRi Labs/OU=IS/CN=ShuHaRi Root CA/emailAddress=info@${DOMAIN}" \
        -out certs/ca.cert.pem

    chmod 444 certs/ca.cert.pem
    tree "${CA_DIR}"
    echo ">>> Root CA initialized. Next: run './pki-lab.sh subca-init' on Sub CA (${SUBCA_IP})."
}

cmd_subca_init() {
    install_base_pkgs
    verify_host_and_dns

    echo ">>> Creating Sub CA directory structure and database..."
    mkdir -p "${SUBCA_DIR}"/{certs,crl,csr,newcerts,private}
    chmod 700 "${SUBCA_DIR}/private"
    cd "${SUBCA_DIR}"
    : > index.txt
    : > index.txt.attr
    echo 1000 > serial
    echo 1000 > crlnumber

    write_subca_cnf "${SUBCA_DIR}/subca.cnf"

    echo ">>> Generating Sub CA 4096-bit encrypted private key..."
    rm -f private/subca.key.pem
    openssl genrsa -aes256 -passout "pass:${SUBCA_PASS}" -out private/subca.key.pem 4096
    chmod 400 private/subca.key.pem

    echo ">>> Generating Sub CA CSR..."
    openssl req -config subca.cnf -new -sha256 \
        -key private/subca.key.pem \
        -passin "pass:${SUBCA_PASS}" \
        -subj "/C=IN/ST=MH/L=Pune/O=ShuHaRi Labs/OU=IS/CN=ShuHaRi Sub CA/emailAddress=info@${DOMAIN}" \
        -out csr/subca.csr.pem

    echo ">>> Exporting Sub CA CSR to Root CA (${ROOTCA_IP})..."
    scp "${SUBCA_DIR}/csr/subca.csr.pem" "${USER_NAME}@${ROOTCA_IP}:${CA_DIR}/subca/csr/"

    echo ">>> Sub CA CSR exported. Next: run './pki-lab.sh rootca-sign-subca' on Root CA (${ROOTCA_IP})."
}

cmd_rootca_sign_subca() {
    cd "${CA_DIR}"
    if [[ ! -f subca/csr/subca.csr.pem ]]; then
        echo "Error: ${CA_DIR}/subca/csr/subca.csr.pem not found. Run subca-init first." >&2
        exit 1
    fi

    echo ">>> Signing Sub CA CSR with Root CA (10 years)..."
    openssl ca -batch -config rootca.cnf \
        -extensions v3_intermediate_ca \
        -days 3650 -notext -md sha256 \
        -passin "pass:${ROOTCA_PASS}" \
        -in subca/csr/subca.csr.pem \
        -out subca/certs/subca.cert.pem

    chmod 444 subca/certs/subca.cert.pem

    echo ">>> Verifying database and checksums..."
    echo "--- index.txt ---"
    cat index.txt
    echo "--- serial / serial.old ---"
    cat serial
    cat serial.old
    echo "--- MD5 match check ---"
    md5sum subca/certs/subca.cert.pem newcerts/1000.pem
    echo "--- Chain verify ---"
    openssl verify -CAfile certs/ca.cert.pem subca/certs/subca.cert.pem

    echo ">>> Exporting signed Sub CA certificate back to Sub CA (${SUBCA_IP})..."
    scp "${CA_DIR}/subca/certs/subca.cert.pem" "${USER_NAME}@${SUBCA_IP}:${SUBCA_DIR}/certs/"

    echo ">>> Done. Next: run './pki-lab.sh deb3-init' on Deb3 (${DEB3_IP})."
}

cmd_deb3_init() {
    install_base_pkgs
    verify_host_and_dns

    echo ">>> Creating web server certificate directory and 2048-bit key..."
    mkdir -p "${WEB_DIR}"
    cd "${WEB_DIR}"
    write_subca_cnf "${WEB_DIR}/subca.cnf"

    openssl genrsa -out "www.${DOMAIN}.key.pem" 2048
    chmod 400 "www.${DOMAIN}.key.pem"

    echo ">>> Generating CSR for www.${DOMAIN}..."
    openssl req -config subca.cnf \
        -key "www.${DOMAIN}.key.pem" \
        -new -sha256 \
        -subj "/C=IN/ST=MH/L=Pune/O=ShuHaRi Labs/OU=IS/CN=www.${DOMAIN}/emailAddress=info@${DOMAIN}" \
        -out "www.${DOMAIN}.csr.pem"

    echo ">>> Copying web CSR to Sub CA (${SUBCA_IP})..."
    scp "${WEB_DIR}/www.${DOMAIN}.csr.pem" "${USER_NAME}@${SUBCA_IP}:${SUBCA_DIR}/csr/"

    echo ">>> Web CSR sent. Next: run './pki-lab.sh subca-sign-web' on Sub CA (${SUBCA_IP})."
}

cmd_subca_sign_web() {
    cd "${SUBCA_DIR}"
    if [[ ! -f "csr/www.${DOMAIN}.csr.pem" ]]; then
        echo "Error: ${SUBCA_DIR}/csr/www.${DOMAIN}.csr.pem not found. Run deb3-init first." >&2
        exit 1
    fi

    echo ">>> Signing web server CSR with Sub CA (375 days)..."
    openssl ca -batch -config subca.cnf \
        -extensions server_cert \
        -days 375 -notext -md sha256 \
        -passin "pass:${SUBCA_PASS}" \
        -in "csr/www.${DOMAIN}.csr.pem" \
        -out "certs/www.${DOMAIN}.cert.pem"

    chmod 444 "certs/www.${DOMAIN}.cert.pem"

    echo ">>> Copying signed web certificate and Sub CA certificate to Deb3 (${DEB3_IP})..."
    scp "${SUBCA_DIR}/certs/www.${DOMAIN}.cert.pem" \
        "${SUBCA_DIR}/certs/subca.cert.pem" \
        "${USER_NAME}@${DEB3_IP}:${WEB_DIR}/"

    echo ">>> Done. Next: run './pki-lab.sh deb3-apache' on Deb3 (${DEB3_IP})."
}

cmd_deb3_apache() {
    cd "${WEB_DIR}"

    if [[ ! -f ca.cert.pem ]]; then
        echo ">>> Pulling Root CA certificate from Root CA (${ROOTCA_IP})..."
        scp "${USER_NAME}@${ROOTCA_IP}:${CA_DIR}/certs/ca.cert.pem" "${WEB_DIR}/"
    fi

    for f in "www.${DOMAIN}.cert.pem" subca.cert.pem ca.cert.pem "www.${DOMAIN}.key.pem"; do
        if [[ ! -f "${f}" ]]; then
            echo "Error: Missing ${WEB_DIR}/${f}." >&2
            exit 1
        fi
    done

    echo ">>> Building certificate chain bundle and verifying trust chain..."
    cat "www.${DOMAIN}.cert.pem" subca.cert.pem ca.cert.pem > bundle.cert.pem
    openssl verify -CAfile ca.cert.pem -untrusted subca.cert.pem "www.${DOMAIN}.cert.pem"

    echo ">>> Installing and configuring Apache2 HTTPS..."
    sudo apt-get update -qq
    sudo apt-get install -y -qq apache2 curl

    sudo mkdir -p /etc/apache2/ssl
    sudo cp "${WEB_DIR}/bundle.cert.pem" /etc/apache2/ssl/
    sudo cp "${WEB_DIR}/www.${DOMAIN}.key.pem" /etc/apache2/ssl/
    sudo chmod 600 /etc/apache2/ssl/*

    sudo a2enmod ssl
    sudo a2ensite default-ssl

    if [[ ! -f /etc/apache2/sites-available/default-ssl.conf.bak ]]; then
        sudo cp /etc/apache2/sites-available/default-ssl.conf /etc/apache2/sites-available/default-ssl.conf.bak
    fi

    sudo tee /etc/apache2/sites-available/default-ssl.conf > /dev/null <<EOF
<VirtualHost _default_:443>
    ServerAdmin info@${DOMAIN}
    ServerName www.${DOMAIN}:443
    DocumentRoot /var/www/html

    ErrorLog \${APACHE_LOG_DIR}/error.log
    CustomLog \${APACHE_LOG_DIR}/access.log combined

    SSLEngine on
    SSLCertificateFile      /etc/apache2/ssl/bundle.cert.pem
    SSLCertificateKeyFile   /etc/apache2/ssl/www.${DOMAIN}.key.pem

    <FilesMatch "\.(cgi|shtml|phtml|php)\$">
        SSLOptions +StdEnvVars
    </FilesMatch>
    <Directory /usr/lib/cgi-bin>
        SSLOptions +StdEnvVars
    </Directory>
</VirtualHost>
EOF

    sudo apache2ctl configtest
    sudo systemctl enable --now apache2
    sudo systemctl restart apache2

    echo ">>> Testing HTTPS with Root CA trust verification..."
    curl --cacert "${WEB_DIR}/ca.cert.pem" -I "https://www.${DOMAIN}"
    echo ">>> Apache2 HTTPS setup complete!"
}

usage() {
    cat <<EOF
Usage: $0 <step>

Run in this exact order across the 3 VMs:
  1. rootca-init        (on rootca - ${ROOTCA_IP})
  2. subca-init         (on subca  - ${SUBCA_IP})
  3. rootca-sign-subca  (on rootca - ${ROOTCA_IP})
  4. deb3-init          (on deb3   - ${DEB3_IP})
  5. subca-sign-web     (on subca  - ${SUBCA_IP})
  6. deb3-apache        (on deb3   - ${DEB3_IP})
EOF
}

case "${1:-}" in
    rootca-init)       cmd_rootca_init ;;
    subca-init)        cmd_subca_init ;;
    rootca-sign-subca) cmd_rootca_sign_subca ;;
    deb3-init)         cmd_deb3_init ;;
    subca-sign-web)    cmd_subca_sign_web ;;
    deb3-apache)       cmd_deb3_apache ;;
    *)                 usage; exit 1 ;;
esac