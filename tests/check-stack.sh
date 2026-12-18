#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cat >"$tmp/idp.xml" <<'XML'
<EntityDescriptor xmlns="urn:oasis:names:tc:SAML:2.0:metadata" entityID="https://example.org/idp">
  <IDPSSODescriptor protocolSupportEnumeration="urn:oasis:names:tc:SAML:2.0:protocol"/>
</EntityDescriptor>
XML
python cloudformation/build.py "$tmp/idp.xml" >"$tmp/stack.yaml"
cfn-lint "$tmp/stack.yaml"
python - "$tmp/stack.yaml" <<'PY'
from pathlib import Path
import subprocess
import sys
import yaml
from cloudformation.build import render

try:
    render('<!DOCTYPE sample><sample/>')
except ValueError as exc:
    assert 'DTD' in str(exc)
else:
    raise AssertionError('Unexpected DTD accepted')


text = Path(sys.argv[1]).read_text()
assert all(marker not in text for marker in ('__ENTITY_ID__', '__IDP_XML__', '__NGINX__'))
stack = yaml.load(text, Loader=yaml.BaseLoader)
resources = stack['Resources']
saml = resources['Domain']['Properties']['AdvancedSecurityOptions']['SAMLOptions']
assert saml['Idp']['EntityId'] == 'https://example.org/idp'
assert saml['RolesKey'] == 'Role'
script = resources['LaunchTemplate']['Properties']['LaunchTemplateData']['UserData']['Fn::Base64']
assert len(script.encode()) < 16384
script = script.replace('${Hostname}', 'opensearch.example.com')
config = script.split("<<'NGINX'\n")[1].split('\nNGINX\n')[0]
# YAML block scalars strip the common indent before Bash receives the script.
assert script.splitlines().count('NGINX') == 1
assert config == Path('nginx/dashboards.conf').read_text().rstrip()
subprocess.run(['bash', '-n'], input=script, text=True, check=True)
PY
