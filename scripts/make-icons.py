#!/usr/bin/env python3
"""Draws the app icons as Icon Composer files, plus the pictures for the choice in Settings. Needs Xcode."""
import colorsys, json, math, os, shutil, subprocess
root = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "Rawly", "Resources")
tool = os.path.join(os.environ["DEVELOPER_DIR"], "..", "Applications", "Icon Composer.app", "Contents", "Executables", "ictool")
def svg(body): return f'<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024">{body}</svg>'
n=0
def grad(a,b,y0=0,y1=1024,x0=0,x1=0,mid=None):
    global n; n+=1
    stops=f'<stop offset="0" stop-color="{a}"/>'+(f'<stop offset="0.5" stop-color="{mid}"/>' if mid else '')+f'<stop offset="1" stop-color="{b}"/>'
    return f'<defs><linearGradient id="g{n}" gradientUnits="userSpaceOnUse" x1="{x0}" y1="{y0}" x2="{x1}" y2="{y1}">{stops}</linearGradient></defs>', f'url(#g{n})'
def g(shape,*a,**k): d,f=grad(*a,**k); return d+shape.replace('FILL',f)
def rgb(h): return 'srgb:'+','.join(f'{int(h[i:i+2],16)/255:.5f}' for i in (1,3,5))+',1.00000'
icons={}
def icon(name,bg,groups,glass=0.0):
    """groups: front to back, each a list of SVG bodies"""
    icons[name]=(bg,groups,glass)
P=lambda x,y:f'{x:.1f} {y:.1f}'
FACE='#0B4FB3'
def face(cx,ey,h=148): # exactly the eyes and smile of Cove
    return f'<rect fill="{FACE}" x="{cx-174}" y="{ey}" width="68" height="{h}" rx="34"/><rect fill="{FACE}" x="{cx+106}" y="{ey}" width="68" height="{h}" rx="34"/><path fill="none" stroke="{FACE}" stroke-width="30" stroke-linecap="round" d="M{cx-70} {ey+198}c38.5 35 101.5 35 140 0"/>'
cove=('#1E86FA','#8CC4FF')
# In the style of my app Cove
icon('AppIconCamera',cove,[[face(512,650)],[g('<path fill="FILL" d="M196 560V452C196 424 216 404 244 404H290C318 404 338 424 338 452V560Z"/><path fill="FILL" d="M112 1100V640C112 546 188 470 282 470H318C352 470 366 446 382 414L392 394C408 362 432 346 468 346H556C592 346 616 362 632 394L642 414C658 446 672 470 706 470H742C836 470 912 546 912 640V1100Z"/>','#F1F8FF','#ffffff',346,800)]])
# The standard icon: before and after
r=322
icon('AppIcon',('#34363D','#141519'),[
 ['<rect x="498" y="112" width="28" height="800" rx="14" fill="#fff"/><circle cx="512" cy="512" r="58" fill="#fff"/>'],
 [g(f'<path fill="FILL" d="M512 {512-r}A{r} {r} 0 0 1 512 {512+r}Z"/>','#2F7BFF','#FFC247',190,834,mid='#FF6B5E')],
 [g(f'<path fill="FILL" d="M512 {512-r}A{r} {r} 0 0 0 512 {512+r}Z"/>','#B9BCC4','#6B6E78',190,834)]])
# Curve
S='C330 836 392 700 512 512C632 324 694 188 '
icon('AppIconCurve',('#6A5CFF','#FF6F91'),[
 ['<circle cx="393" cy="697" r="58" fill="#fff"/><circle cx="631" cy="327" r="58" fill="#fff"/>'],
 ['<path fill="none" stroke="#fff" stroke-width="50" stroke-linecap="round" d="M176 836'+S+'848 188"/>'],
 ['<path fill="#ffffff" fill-opacity="0.22" d="M0 1024V836H176'+S+'848 188H1024V1024Z"/>']])
# Photo with a sparkle
def star(cx,cy,s,k=0.16): return f'M{cx} {cy-s}C{cx+s*k} {cy-s*k*1.6} {cx+s*k*1.6} {cy-s*k} {cx+s} {cy}C{cx+s*k*1.6} {cy+s*k} {cx+s*k} {cy+s*k*1.6} {cx} {cy+s}C{cx-s*k} {cy+s*k*1.6} {cx-s*k*1.6} {cy+s*k} {cx-s} {cy}C{cx-s*k*1.6} {cy-s*k} {cx-s*k} {cy-s*k*1.6} {cx} {cy-s}Z'
icon('AppIconSparkle',('#FF8A3D','#FF3D77'),[
 [f'<path fill="#fff" d="{star(738,286,168)}"/>'],
 ['<path fill="#FF5C6C" d="M236 742L392 560C420 528 462 528 490 560L566 648L604 606C630 578 668 578 694 606L788 706C812 734 798 772 760 772H262C226 772 212 770 236 742Z"/>'],
 ['<rect x="160" y="300" width="704" height="552" rx="132" fill="#fff"/>']])
# Color wheel
seg=[]
N=36; ro,ri=356,214
for i in range(N):
    a0,a1=math.radians(i*360/N-90),math.radians((i+1)*360/N-90+.6); c='#%02x%02x%02x'%tuple(int(v*255) for v in colorsys.hsv_to_rgb(i/N,0.78,1))
    q=lambda r,a:P(512+r*math.cos(a),512+r*math.sin(a))
    seg.append(f'<path fill="{c}" d="M{q(ro,a0)}A{ro} {ro} 0 0 1 {q(ro,a1)}L{q(ri,a1)}A{ri} {ri} 0 0 0 {q(ri,a0)}Z"/>')
k=math.radians(-38); rm=(ro+ri)/2
icon('AppIconWheel',('#303239','#121316'),[[f'<circle cx="{512+rm*math.cos(k):.1f}" cy="{512+rm*math.sin(k):.1f}" r="96" fill="#fff"/>'],[''.join(seg)]])

# 13 lens: dark metal, colored coating ring, deep glass
def ring(ro,ri,N,colf,rot=-90):
    out=[]
    for i in range(N):
        a0,a1=math.radians(i*360/N+rot),math.radians((i+1)*360/N+rot+.5); q=lambda r,a:P(512+r*math.cos(a),512+r*math.sin(a))
        out.append(f'<path fill="{colf(i/N)}" d="M{q(ro,a0)}A{ro} {ro} 0 0 1 {q(ro,a1)}L{q(ri,a1)}A{ri} {ri} 0 0 0 {q(ri,a0)}Z"/>')
    return ''.join(out)
stops=['#FFC93C','#FF8A2B','#FF4F5E','#E23FA8','#8C4DFF','#3F7BFF','#22B8E6','#2FCB7A','#9FD93A','#FFC93C']
def mix(t):
    t*=len(stops)-1; k=min(int(t),len(stops)-2); f=t-k; a,b=stops[k],stops[k+1]
    return '#'+''.join('%02x'%round(int(a[j:j+2],16)*(1-f)+int(b[j:j+2],16)*f) for j in (1,3,5))
def radial(cx,cy,r,st):
    global n; n+=1
    return f'<defs><radialGradient id="g{n}" gradientUnits="userSpaceOnUse" cx="{cx}" cy="{cy}" r="{r}">'+''.join(f'<stop offset="{o}" stop-color="{c}"/>' for o,c in st)+'</radialGradient></defs>',f'url(#g{n})'
d1,f1=radial(470,440,250,[(0,'#5A6BFF'),(.45,'#33237E'),(1,'#0B0920')]); d2,f2=radial(500,490,110,[(0,'#141033'),(1,'#05040D')])
icon('AppIconLens',('#4A4D57','#17181C'),[
 ['<ellipse cx="438" cy="424" rx="52" ry="34" transform="rotate(-38 438 424)" fill="#fff" fill-opacity="0.92"/><circle cx="596" cy="604" r="17" fill="#fff" fill-opacity="0.55"/>',
  d2+f'<circle cx="512" cy="512" r="104" fill="{f2}"/>'],
 [d1+f'<circle cx="512" cy="512" r="216" fill="{f1}"/>'],
 [ring(306,204,72,mix)],
 [g('<circle cx="512" cy="512" r="392" fill="FILL"/>','#2B2D34','#0C0D10',120,904)+''.join(f'<rect x="506" y="138" width="12" height="{46 if i%3 else 60}" rx="6" fill="#fff" fill-opacity="{0.35 if i%3 else 0.9}" transform="rotate({i*10-60} 512 512)"/>' for i in range(13))]])


def build(name, bg, groups, glass):
    d = f"{root}/{name}.icon"; shutil.rmtree(d, ignore_errors=True); os.makedirs(d + "/Assets"); js = []
    for i, layers in enumerate(groups):
        L = []
        for j, body in enumerate(layers):
            open(f"{d}/Assets/l{i}{j}.svg", "w").write(svg(body)); L.append({"image-name": f"l{i}{j}.svg", "name": f"l{i}{j}"})
        js.append({"layers": L, "shadow": {"kind": "neutral", "opacity": 0.35}, "translucency": {"enabled": glass > 0, "value": glass or 0.5}})
    fill = {"linear-gradient": [rgb(bg[0]), rgb(bg[1])], "orientation": {"start": {"x": 0.5, "y": 0}, "stop": {"x": 0.5, "y": 1}}}
    json.dump({"fill": fill, "groups": js, "supported-platforms": {"squares": "shared"}}, open(d + "/icon.json", "w"), indent=2)
    p = f"{root}/Assets.xcassets/{name}Picture.imageset"; os.makedirs(p, exist_ok=True)
    subprocess.run([tool, d, "--export-image", "--output-file", f"{p}/icon.png", "--platform", "macOS", "--rendition", "Default", "--width", "512", "--height", "512", "--scale", "1"], check=True, capture_output=True)
    json.dump({"images": [{"filename": "icon.png", "idiom": "universal"}], "info": {"author": "xcode", "version": 1}}, open(p + "/Contents.json", "w"), indent=2)

for name, (bg, groups, glass) in icons.items(): build(name, bg, groups, glass)
print(*icons, sep="\n")
