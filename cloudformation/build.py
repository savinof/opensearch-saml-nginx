"""Render a self-contained template from trusted Identity Center metadata."""
import argparse
import json
from pathlib import Path
from textwrap import indent
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parent
MD = '{urn:oasis:names:tc:SAML:2.0:metadata}'


def render(xml):
    if '<!DOCTYPE' in xml or '<!ENTITY' in xml or '\x00' in xml:
        raise ValueError('Use UTF-8 metadata without a DTD or entity declarations')
    entity = ET.fromstring(xml)
    entity_id = entity.get('entityID', '').strip()
    if (entity.tag != MD + 'EntityDescriptor' or not entity_id
            or entity.find(MD + 'IDPSSODescriptor') is None):
        raise ValueError('Expected the IdP metadata XML from IAM Identity Center')
    if '{{resolve:' in xml:
        raise ValueError('Dynamic CloudFormation references are not valid metadata')
    nginx = (ROOT.parent / 'nginx/dashboards.conf').read_text().rstrip()
    nginx = nginx.replace('opensearch.example.com', '${Hostname}')
    template = (ROOT / 'template.yaml').read_text()
    template = template.replace('            __NGINX__', indent(nginx, ' ' * 12))
    template = template.replace('__ENTITY_ID__', json.dumps(entity_id))
    return template.replace('__IDP_XML__', json.dumps(xml))


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('metadata', type=Path)
    args = parser.parse_args()
    print(render(args.metadata.read_text(encoding='utf-8-sig')), end='')
