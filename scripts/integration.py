#!/usr/bin/env python3
"""Real CLI tests using generated pixels; optional proprietary RAW samples via XPIX_RAW_DIR."""
import concurrent.futures
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

repo = Path(__file__).resolve().parent.parent
binary = repo / '.build/release/xpix'
with tempfile.TemporaryDirectory(prefix='xpix-integration-') as temp:
    root = Path(temp)
    env = dict(os.environ, XDG_CONFIG_HOME=str(root/'config'), XDG_DATA_HOME=str(root/'data'))
    fixture = root/'fixture'
    subprocess.run(['xcrun','swiftc',str(repo/'scripts/test-fixture.swift'),'-o',str(fixture)],check=True)
    subprocess.run([str(fixture),str(root)],check=True)
    input = root/'input.png'
    count = 0
    def run(*args, ok=True):
        global count
        result = subprocess.run([str(binary),*map(str,args)],capture_output=True,text=True,env=env)
        assert (result.returncode == 0) == ok, (args,result.returncode,result.stdout,result.stderr)
        count += 1
        return result.stdout
    def inspect(path):
        return json.loads(subprocess.check_output([str(fixture),'--inspect',str(path)],text=True))
    assert 'macOS' in run('--help')
    assert run('--version').strip() == '0.1.0'
    for cmd in ['adjust','crop','resize','watermark','info','lut','config','process']:
        run(cmd,'--help')
    cfg=root/'custom.toml'
    run('-c',cfg,'config','init')
    run('config','init','-c',cfg,ok=False)
    assert str(cfg) in run('-c',cfg,'config','path')
    assert 'quality = 95' in run('-c',cfg,'config','show')
    assert 'quality = 95' in run('config','show','-c',cfg)
    run('adjust',input)
    assert (root/'input_adjusted.png').exists()
    run('adjust',input,'-b','20','-t','10','-s','5','-e','3','--gamma','1.2','--temperature','5800','--dehaze','10','--sharpen','20','-o',root/'adjust.jpg')
    assert inspect(root/'adjust.jpg')['type'] == 'public.jpeg'
    run('adjust',input,'--gamma','0',ok=False)
    run('adjust',input,'--brightness','nan',ok=False)
    run('adjust',input,'--ev','1',ok=False)
    run('adjust',input,'-o',input,ok=False)
    for p in ['NN','NEG','NCG','VV','VV2']:
        run('adjust',input,'--lut',p,'-b','999','-o',root/(p+'.jpg'))
    run('adjust',input,'--lut','NOPE',ok=False)
    keys=[line.split()[0] for line in run('lut').splitlines()]
    assert keys == sorted(['NN','NEG','NCG','VV','VV2'])
    run('crop',input,'-x','10','-y','20','-w','100','-h','50','-o',root/'crop.png')
    cropped = inspect(root/'crop.png')
    assert (cropped['width'], cropped['height'], cropped['type']) == (100, 50, 'public.png')
    assert cropped['depth'] == 8
    run('crop',input,'-w','0','-h','20',ok=False)
    run('resize',input,'-w','80','-h','80','-k','false','-o',root/'stretch.png')
    assert inspect(root/'stretch.png')['height'] == 80
    run('resize',input,'-w','80','-k','-o',root/'fit.png')
    assert inspect(root/'fit.png')['height'] == 50
    run('resize',input,'-w','80','--keep-ratio=false','-h','80','-o',root/'bool.png')
    for p in ['top-left','top-center','top-right','bottom-left','bottom-center','bottom-right','center']:
        run('watermark',input,'-t','中文 📷 {{upper .FileName}}','-p',p,'--opacity','0.5','-o',root/(p+'.png'))
    run('watermark',input,'--image',root/'mark.png','-o',root/'image-mark.png')
    run('watermark',input,'--text','test','--opacity','0','-o',root/'invisible.png')
    run('watermark',input,'--text','{{.Unknown}}',ok=False)
    run('watermark',input,ok=False)
    run('watermark',input,'--text','x','--opacity','1.1',ok=False)
    run('process',input,'--lut','NN','--crop','10,10,200,100','-w','100','--text','{{formatDateTime (now) "2006-01-02"}}','-o',root/'pipeline.png')
    assert inspect(root/'pipeline.png')['height'] == 50
    run('process',input,'--crop','1,2,invalid,30,40',ok=False)
    for quality in [10,95]:
        cfg.write_text('[output]\nquality='+str(quality)+'\n')
        run('-c',cfg,'adjust',input,'-o',root/f'q{quality}.jpg')
    assert (root/'q95.jpg').stat().st_size > (root/'q10.jpg').stat().st_size * 1.5
    cfg.write_text('[output]\nformat="png"\n')
    run('adjust',input,'-c',cfg,'-o',root/'mismatch.jpg',ok=False)
    for ext, space, profile in [('png','display-p3','Display P3'), ('tiff','adobe-rgb','Adobe RGB (1998)')]:
        cfg.write_text(f'[output]\nformat="{ext}"\nbit_depth=16\ncolor_space="{space}"\n')
        output = root/f'wide.{ext}'
        run('process',input,'-c',cfg,'-o',output)
        encoded = inspect(output)
        assert encoded['type'] == 'public.'+ext and encoded['depth'] == 16, encoded
        assert encoded['profile'] == profile, encoded
    cfg.write_text('[output]\nbit_depth=16\n')
    run('process',input,'-c',cfg,'-o',root/'invalid-16.jpg',ok=False)
    assert not (root/'invalid-16.jpg').exists()
    cube=root/'identity.cube'
    cube.write_text('LUT_3D_SIZE 2\n'+'\n'.join(f'{r} {g} {b}' for b in [0,1] for g in [0,1] for r in [0,1]))
    run('adjust',input,'--cube',cube,'-o',root/'cube.png')
    # Seed isolated state so legacy migration never imports the developer's real counter.
    (root/'data/xpix').mkdir(parents=True,exist_ok=True)
    (root/'data/xpix/id.json').write_text('{"id":0}')
    def increment(i):
        return run('watermark',input,'--text','ID {{nextId}}','-o',root/f'id{i}.png')
    with concurrent.futures.ThreadPoolExecutor(max_workers=4) as executor:
        list(executor.map(increment,range(12)))
    assert json.loads((root/'data/xpix/id.json').read_text())['id'] == 12
    second=root/'space name.png';shutil.copy(input,second)
    run('adjust',input,second)
    assert (root/'space name_adjusted.png').exists()
    run('adjust',input,second,'-o',root/'shared.jpg',ok=False)
    raw_dir=os.environ.get('XPIX_RAW_DIR')
    if raw_dir:
        for raw in sorted(Path(raw_dir).iterdir()):
            if raw.suffix.lower() not in ['.arw','.rw2']: continue
            run('process',raw,'--ev','0.3','--temperature','5200','-w','1024','--text','{{.Make}} {{.Model}}','-o',root/(raw.stem+'.jpg'))
            assert inspect(root/(raw.stem+'.jpg'))['width'] == 1024
    print(f'PASS: {count} CLI invocations, real outputs, quality/format, process, and multiprocess IDs')
