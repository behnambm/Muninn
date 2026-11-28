#!/usr/bin/env python3
"""Regenerate both app icons from the shared SVG (macOS, librsvg)."""
import subprocess
import tempfile
from pathlib import Path
from xml.etree import ElementTree as ET

root = Path(__file__).resolve().parents[1]
svg = root / 'assets/crow.svg'
ns = 'http://schemas.android.com/apk/res/android'
ET.register_namespace('android', ns)
vector = ET.Element('vector', {f'{{{ns}}}{k}': v for k, v in {
    'width': '108dp', 'height': '108dp', 'viewportWidth': '128', 'viewportHeight': '128'}.items()})
for path in ET.parse(svg).getroot().findall('{http://www.w3.org/2000/svg}path'):
    ET.SubElement(vector, 'path', {f'{{{ns}}}fillColor': path.attrib['fill'],
                                   f'{{{ns}}}pathData': path.attrib['d']})
xml = root / 'android/app/src/main/res/drawable/muninn_crow.xml'
xml.parent.mkdir(parents=True, exist_ok=True)
ET.indent(vector)
ET.ElementTree(vector).write(xml, encoding='utf-8', xml_declaration=True)
with tempfile.TemporaryDirectory() as tmp:
    iconset = Path(tmp) / 'Muninn.iconset'
    iconset.mkdir()
    for size in (16, 32, 128, 256, 512):
        for scale in (1, 2):
            filename = f'icon_{size}x{size}{"@2x" if scale == 2 else ""}.png'
            subprocess.run(['rsvg-convert', '-w', str(size * scale), '-h', str(size * scale),
                            '-o', str(iconset / filename), str(svg)], check=True)
    subprocess.run(['iconutil', '-c', 'icns', '-o', str(root / 'assets/Muninn.icns'), str(iconset)], check=True)
