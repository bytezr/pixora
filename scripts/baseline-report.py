#!/usr/bin/env python3
"""Build a local report from actual Go baseline results; no image processing."""
import csv
import html
import pathlib
import sys

root = pathlib.Path(sys.argv[1]).resolve()
sections = []
for directory in sorted(root.iterdir()):
    results = directory / 'results.tsv'
    if not directory.is_dir() or not results.is_file():
        continue
    cards = []
    with results.open() as stream:
        for row in csv.DictReader(stream, delimiter='\t'):
            name = row['command']
            status = '成功' if row['exit_code'] == '0' else '失败：exit ' + row['exit_code']
            prefix = html.escape(directory.name + '/' + name, quote=True)
            media = f'<a href="{prefix}.jpg"><img loading="lazy" src="{prefix}.jpg" alt="{html.escape(name)}"></a>' if (directory / (name + '.jpg')).is_file() and row['exit_code'] == '0' else ''
            cards.append(f'<article><h3>{html.escape(name)} · {status}</h3>{media}<p><a href="{prefix}.log">执行日志</a></p></article>')
    sections.append(f'<h2>{html.escape(directory.name)}</h2><div class="grid">' + ''.join(cards) + '</div>')
page = '''<!doctype html><html lang="zh-CN"><meta charset="utf-8"><meta name="viewport" content="width=device-width"><title>xpix Go 视觉基线</title><style>body{font:16px system-ui;max-width:1500px;margin:40px auto;padding:20px;background:#fafafa;color:#222}.grid{display:grid;grid-template-columns:repeat(auto-fit,minmax(300px,1fr));gap:20px}article{background:white;padding:16px;border:1px solid #ddd}img{width:100%;height:280px;object-fit:contain}a{color:#1759b0}</style><h1>xpix Go 视觉基线</h1><p>仅展示已实际执行的旧版结果。Swift 和富士机内直出对比尚未完成；这些 JPEG 不能替代 RAF 验收。点击图片查看全尺寸，日志保留失败原因。</p>''' + ''.join(sections) + '</html>'
(root / 'index.html').write_text(page)
print(root / 'index.html')
