#!/usr/bin/env python3
"""Render existing photos with the release CLI and build a local Go/Swift/source review."""
from pathlib import Path
import argparse
import html
import subprocess
import json
import hashlib
parser=argparse.ArgumentParser()
parser.add_argument('images',type=Path)
parser.add_argument('--raw',type=Path)
args=parser.parse_args()
repo=Path(__file__).resolve().parent.parent
out=repo/'artifacts/swift-review'
out.mkdir(parents=True,exist_ok=True)
config=out/'config.toml'
config.write_text('[watermark]\nfont_size=0.01\nmargin=160\n[output]\nquality=95\nformat="auto"\n')
binary=repo/'.build/release/xpix'
presets=['NN','NEG','NCG','VV','VV2']
sections=[]
manifest=[]
def render(source,destination,*options):
    subprocess.run([str(binary),'process',str(source),'-c',str(config),*options,'-o',str(destination)],check=True)
    manifest.append(dict(input=str(source),output=destination.name,sha256=hashlib.sha256(destination.read_bytes()).hexdigest()))
def card(label,path):
    return f'<figure><a href="{html.escape(path,quote=True)}"><img loading="lazy" src="{html.escape(path,quote=True)}"></a><figcaption>{html.escape(label)}</figcaption></figure>'
for source in sorted(args.images.glob('X[1-6].JPG')):
    original=out/(source.stem+'-source.jpg')
    # A native no-op conversion gives an orientation-correct local source preview.
    render(source,original)
    sections.append(f'<h2>{source.stem}</h2>')
    for preset in presets:
        dest=out/(source.stem+'-'+preset+'.jpg')
        render(source,dest,'--lut',preset)
        legacy=repo/'artifacts/go-baseline'/source.stem/(preset+'.jpg')
        row=card('原始 JPEG（方向归一化）',original.name)
        if legacy.exists(): row+=card('Go '+preset,'../go-baseline/'+source.stem+'/'+preset+'.jpg')
        row+=card('Swift '+preset+' · 待观感确认',dest.name)
        sections.append('<div class="row">'+row+'</div>')
    render(source,out/(source.stem+'-brightness.jpg'),'-b','20')
if args.raw:
    for source in sorted(args.raw.iterdir()):
        if source.suffix.lower() not in ['.arw','.rw2']:continue
        sections.append('<h2>'+html.escape(source.name)+'</h2><p>无同拍机内 JPEG。ARW 的边缘异常保留供检查，不代表支持验收通过。</p>')
        cards=[]
        for name in ['base']+presets:
            dest=out/(source.stem+'-'+name+'.jpg')
            render(source,dest,*(['--lut',name] if name!='base' else []))
            cards.append(card('Swift '+name,dest.name))
        sections.append('<div class="row">'+''.join(cards)+'</div>')
page='''<!doctype html><html lang="zh-CN"><meta charset="utf-8"><meta name="viewport" content="width=device-width"><title>xpix Swift 视觉验收</title><style>body{font:16px system-ui;background:#171717;color:#eee;margin:30px}.row{display:grid;grid-template-columns:repeat(3,minmax(0,1fr));gap:12px;margin-bottom:28px}figure{margin:0;background:#242424;padding:10px}img{width:100%;height:340px;object-fit:contain}figcaption{padding:8px 0}a{color:#a9d1ff}@media(max-width:850px){.row{grid-template-columns:1fr}}</style><h1>xpix Swift 视觉验收</h1><p>左：提供的 JPEG；中：旧版 Go；右：Swift 原生管线。点击可查看完整像素。预设重新标定，并非旧版数值等价。JPEG 是否为未经编辑的机内直出尚未核实。</p>'''+''.join(sections)+'</html>'
(out/'index.html').write_text(page)
(out/'manifest.json').write_text(json.dumps(manifest,ensure_ascii=False,indent=2))
print(out/'index.html')
