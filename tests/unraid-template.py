"""Validate template v2 defaults without running Unraid or mounting host paths."""

import xml.etree.ElementTree as ET

root = ET.parse('unraid/opencode.xml').getroot()
assert root.tag == 'Container' and root.get('version') == '2'
assert root.findtext('Name') == 'opencode'
assert root.findtext('Repository') == 'ghcr.io/firbykirby/opencode-dev:latest'
assert root.findtext('Network') == 'bridge'
assert root.findtext('Privileged') == 'false'
assert root.findtext('WebUI') == 'http://[IP]:[PORT:4096]/'
icon = root.findtext('Icon') or ''
assert icon.startswith('https://') and root.find('Icon') is not None
for tag in ('ExtraParams', 'PostArgs', 'Data', 'Networking', 'Environment'):
    assert root.find(tag) is None, f'Unexpected deployment override: {tag}'
configs = root.findall('Config')
assert all(c.get('Type') in ('Path', 'Port', 'Variable') for c in configs)
paths = [c for c in configs if c.get('Type') == 'Path']
assert len(paths) == 2 and {c.get('Target') for c in paths} == {'/home/opencode', '/workspace'}
assert all(c.get('Required') == 'true' and c.get('Mode') == 'rw' for c in paths)
home = next(c for c in paths if c.get('Target') == '/home/opencode')
assert home.get('Default') == home.text == '/mnt/user/appdata/opencode'
assert not next(c for c in paths if c.get('Target') == '/workspace').get('Default')
ports = [c for c in configs if c.get('Type') == 'Port']
assert len(ports) == 1 and ports[0].get('Target') == '4096' and ports[0].get('Mode') == 'tcp'
variables = [c for c in configs if c.get('Type') == 'Variable']
assert len(variables) == 4 and {c.get('Target') for c in variables} == {'PUID', 'PGID', 'TZ', 'OPENCODE_PASSWORD'}
timezone = next(c for c in variables if c.get('Target') == 'TZ')
assert timezone.get('Default') == timezone.text == 'America/Chicago'
password = next(c for c in variables if c.get('Target') == 'OPENCODE_PASSWORD')
assert password.get('Mask') == password.get('Required') == 'true'
assert not password.text and password.get('Default') == ''
print('Unraid template: two required paths, bridge networking, no privileged overrides, TZ exposed.')
