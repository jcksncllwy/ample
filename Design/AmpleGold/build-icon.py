#!/usr/bin/env python3
"""Writes AppIcon.svg: Ample's symbol as gold leaf pressed into green leather.

Standard library only. Run it here, then:
  rsvg-convert -w 1024 -h 1024 AppIcon.svg -o ../../AmperfyKit/Assets/AmpleGold.icon/Assets/Icon.png
"""
import math, random, sys

# --- symbol, measured from Logo.png (max error 0.5 px), in its own 1024 space
A, B, C = (244.2, 317.3), (246.5, 707.6), (719.6, 512.5)   # disc, ring, target
S, DX, DY = 0.95, 16, 0            # scale about the centre, optical shift
RA = RB = 104.7; RBi = 60          # ring hole 59.2 -> 60
RC = 164.9; RCi = 109; DOT = 44.6  # hole 104.7 -> 109
BAR = 55                           # 38.9 -> 55, so the bars hold leaf when pressed
FIL = 30                           # bar/circle fillets, pressed leather has no sharp inner corner
WALL, WALLI = 21, 17.5             # wall width in output px: outline, holes

def P(p): return (512+(p[0]-512)*S+DX, 512+(p[1]-512)*S+DY)
A, B, C = map(P, (A, B, C))
RA, RB, RBi, RC, RCi, DOT, BAR, FIL = (v*S for v in (RA, RB, RBi, RC, RCi, DOT, BAR, FIL))
f1 = lambda v: f"{v:.1f}"
pt = lambda p: f"{p[0]:.2f} {p[1]:.2f}"

def outline(o):
    """Outer contour offset outwards by o, clockwise on screen."""
    h, f = BAR/2+o, FIL-o
    def ends(c, r, d, side):
        """fillet between circle c,r and the bar edge on `side` (+1 = clockwise side) of direction d"""
        r += o
        n = (-d[1]*side, d[0]*side)
        x = math.sqrt((r+f)**2-(h+f)**2); k = r/(r+f)
        on_c = (c[0]+(d[0]*x+n[0]*(h+f))*k, c[1]+(d[1]*x+n[1]*(h+f))*k)
        on_l = (c[0]+d[0]*x+n[0]*h, c[1]+d[1]*x+n[1]*h)
        return on_c, on_l
    def u(p, q):
        l = math.dist(p, q); return ((q[0]-p[0])/l, (q[1]-p[1])/l)
    ac, ca, bc, cb = u(A, C), u(C, A), u(B, C), u(C, B)
    arc = lambda r, big, sw, p: f"A{r:.2f} {r:.2f} 0 {big} {sw} {pt(p)}"
    fil = lambda p: arc(f, 0, 0, p)
    a0, a0l = ends(A, RA, ac, 1);  a1, a1l = ends(A, RA, ac, -1)
    c0, c0l = ends(C, RC, ca, 1);  c1, c1l = ends(C, RC, cb, -1)
    b0, b0l = ends(B, RB, bc, 1);  b1, b1l = ends(B, RB, bc, -1)
    c2, c2l = ends(C, RC, cb, 1);  c3, c3l = ends(C, RC, ca, -1)
    return (f"M{pt(a0)}{arc(RA+o,1,1,a1)}{fil(a1l)}L{pt(c0l)}{fil(c0)}{arc(RC+o,1,1,c1)}{fil(c1l)}"
            f"L{pt(b0l)}{fil(b0)}{arc(RB+o,1,1,b1)}{fil(b1l)}L{pt(c2l)}{fil(c2)}{arc(RC+o,0,1,c3)}{fil(c3l)}"
            f"L{pt(a0l)}{fil(a0)}Z")
def circ(c, r):
    return f"M{c[0]-r:.2f} {c[1]:.2f}a{r:.2f} {r:.2f} 0 1 1 {2*r:.2f} 0a{r:.2f} {r:.2f} 0 1 1 {-2*r:.2f} 0Z"
GOLD = outline(0)+circ(B, RBi)+circ(C, RCi)+circ(C, DOT)
GROOVE = outline(WALL)+circ(B, RBi-WALLI)+circ(C, RCi-WALLI)+circ(C, DOT+WALLI)
ISLANDS = circ(B, RBi-WALLI)+circ(C, RCi-WALLI)+circ(C, DOT+WALLI)

# --- leaf artwork
X0, Y0, X1, Y1 = 90, 160, 950, 870
rnd = random.Random(7)
def voronoi(step):
    pts = []
    y = Y0-step
    while y < Y1+step:
        x = X0-step
        while x < X1+step:
            pts.append((x+rnd.uniform(0, step), y+rnd.uniform(0, step))); x += step
        y += step
    for p in pts:
        poly = [(X0, Y0), (X1, Y0), (X1, Y1), (X0, Y1)]
        for q in pts:
            if q is p or math.dist(p, q) > 4*step: continue
            nx, ny = q[0]-p[0], q[1]-p[1]
            c = (q[0]**2+q[1]**2-p[0]**2-p[1]**2)/2
            out = []
            for i, a in enumerate(poly):
                b = poly[(i+1) % len(poly)]
                da, db = nx*a[0]+ny*a[1]-c, nx*b[0]+ny*b[1]-c
                if da <= 0: out.append(a)
                if da*db < 0:
                    t = da/(da-db); out.append((a[0]+t*(b[0]-a[0]), a[1]+t*(b[1]-a[1])))
            poly = out
            if not poly: break
        if len(poly) > 2: yield poly
facets = []
for poly in voronoi(54):
    v = rnd.uniform(-.25, .31)
    facets.append('<path d="M'+"L".join(f"{f1(x)} {f1(y)}" for x, y in poly)+
                  f'Z" fill="{"#fffbe0" if v > 0 else "#8f5c00"}" fill-opacity="{abs(v):.3f}"/>')
creases = []
for _ in range(int((X1-X0)*(Y1-Y0)*230/(724*844))):
    x, y = rnd.uniform(X0, X1), rnd.uniform(Y0, Y1)
    t, l = rnd.uniform(0, 2*math.pi), rnd.uniform(9, 25)
    d = f"M{f1(x)} {f1(y)}"
    for _ in range(3):
        a, k = t+rnd.uniform(-.45, .45), l*rnd.uniform(.65, 1.1)
        x += k*math.cos(a); y += k*math.sin(a); d += f"L{f1(x)} {f1(y)}"
    creases += [f'<path d="{d}" stroke="#8f5c00" stroke-opacity="0.34"/>',
                f'<path d="{d}" transform="translate(1.6 1.6)" stroke="#fffbe0" stroke-opacity="0.48"/>']
nl = "\n"
FULL = 'filterUnits="userSpaceOnUse" x="0" y="0" width="1024" height="1024"'
BREAK_SEED, GATE_SEED = 44, 15
svg = f'''<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024">
<title>Ample, gold leaf on green leather</title>
<!--
  Gold leaf pressed into green leather. Written by build-icon.py: change that, not this.
  bg + leather: the green gradient and its grain.
  shade: the soft dark around the groove, where the leather bends down.
  islands: leather left standing inside the two rings.
  walls: the groove wall, lit from the top left by the edge's own direction. It is drawn
    over the whole groove; the leaf covers all but the wall itself.
  leaf: the paint (gold gradient, facets, creases) as a pattern.
  rim: burnished edge and hairline breaks along the leaf's own outline.
-->
<defs>
<linearGradient id="bg" x2="0" y2="1">
<stop offset="0" stop-color="#1c4a36"/>
<stop offset="1" stop-color="#0a2a20"/>
</linearGradient>
<linearGradient id="gold" x2="1" y2="1">
<stop offset="0" stop-color="#f7d560"/>
<stop offset="0.4" stop-color="#fbe079"/>
<stop offset="0.68" stop-color="#eec240"/>
<stop offset="1" stop-color="#deb030"/>
</linearGradient>
<filter id="leather" {FULL} color-interpolation-filters="sRGB">
<feTurbulence type="fractalNoise" baseFrequency="0.038" numOctaves="3" seed="11" result="n"/>
<feDiffuseLighting in="n" surfaceScale="5" diffuseConstant="1" lighting-color="#ffffff" result="lit">
<feDistantLight azimuth="225" elevation="55"/>
</feDiffuseLighting>
<feComposite in="lit" in2="SourceGraphic" operator="arithmetic" k1="0.6716" k2="0" k3="0.45" k4="0"/>
</filter>
<filter id="soft" {FULL}>
<feGaussianBlur stdDeviation="3"/>
</filter>
<filter id="crinkle" {FULL} color-interpolation-filters="sRGB">
<feTurbulence type="turbulence" baseFrequency="0.018 0.032" numOctaves="3" seed="5" result="n"/>
<feDiffuseLighting in="n" surfaceScale="4" lighting-color="#ffffff" result="lit">
<feDistantLight azimuth="225" elevation="55"/>
</feDiffuseLighting>
<feComposite in="lit" in2="SourceGraphic" operator="arithmetic" k1="0.3663" k2="0" k3="0.7" k4="0"/>
</filter>
<filter id="shade" {FULL} color-interpolation-filters="sRGB">
<feMorphology in="SourceAlpha" operator="dilate" radius="40"/>
<feGaussianBlur stdDeviation="18" result="wide"/>
<feFlood flood-color="#04160e" flood-opacity="0.95"/>
<feComposite operator="in" in2="wide" result="halo"/>
<feMorphology in="SourceAlpha" operator="dilate" radius="3"/>
<feGaussianBlur stdDeviation="3" result="near"/>
<feFlood flood-color="#020d08" flood-opacity="0.35"/>
<feComposite operator="in" in2="near" result="crease"/>
<feMerge>
<feMergeNode in="halo"/>
<feMergeNode in="crease"/>
</feMerge>
</filter>
<filter id="walls" {FULL} color-interpolation-filters="sRGB">
<feGaussianBlur in="SourceAlpha" stdDeviation="14.7" result="h"/>
<feDiffuseLighting in="h" surfaceScale="60" lighting-color="#ffffff">
<feDistantLight azimuth="45" elevation="35"/>
</feDiffuseLighting>
<feComponentTransfer result="tone">
<feFuncR type="table" tableValues="0.012 0.082 0.373"/>
<feFuncG type="table" tableValues="0.067 0.235 0.616"/>
<feFuncB type="table" tableValues="0.043 0.173 0.486"/>
</feComponentTransfer>
<feComposite in="tone" in2="SourceAlpha" operator="in"/>
</filter>
<filter id="rim" {FULL} color-interpolation-filters="sRGB">
<feGaussianBlur in="SourceAlpha" stdDeviation="2.4"/>
<feComponentTransfer result="cc">
<feFuncA type="linear" slope="4" intercept="-2.87"/>
</feComponentTransfer>
<feComposite in="SourceAlpha" in2="cc" operator="out" result="edge"/>
<feFlood flood-color="#06180f" flood-opacity="0.3"/>
<feComposite operator="in" in2="edge" result="contact"/>
<feGaussianBlur in="SourceAlpha" stdDeviation="9"/>
<feComponentTransfer result="kc">
<feFuncA type="linear" slope="30" intercept="-24.73"/>
</feComponentTransfer>
<feComposite in="SourceAlpha" in2="kc" operator="out" result="band"/>
<feTurbulence type="fractalNoise" baseFrequency="0.055" numOctaves="1" seed="{BREAK_SEED}"/>
<feColorMatrix type="matrix" values="0 0 0 0 0.16  0 0 0 0 0.24  0 0 0 0 0.08  1 0 0 0 0"/>
<feComponentTransfer>
<feFuncA type="table" tableValues="{' '.join(['0']*15+['1']+['0']*17)}"/>
</feComponentTransfer>
<feComposite operator="in" in2="band" result="lines"/>
<feTurbulence type="fractalNoise" baseFrequency="0.045" numOctaves="1" seed="{GATE_SEED}"/>
<feColorMatrix type="matrix" values="0 0 0 0 0  0 0 0 0 0  0 0 0 0 0  9 0 0 0 -4.9" result="gate"/>
<feComposite in="lines" in2="gate" operator="in" result="breaks"/>
<feMerge>
<feMergeNode in="SourceGraphic"/>
<feMergeNode in="breaks"/>
<feMergeNode in="contact"/>
</feMerge>
</filter>
<pattern id="leaf" patternUnits="userSpaceOnUse" width="1024" height="1024">
<g filter="url(#crinkle)">
<rect width="1024" height="1024" fill="url(#gold)"/>
<g filter="url(#soft)">
{nl.join(facets)}
</g>
</g>
<g fill="none" stroke-width="1.1">
{nl.join(creases)}
</g>
</pattern>
<clipPath id="islands">
<path clip-rule="evenodd" d="{ISLANDS}"/>
</clipPath>
</defs>
<rect width="1024" height="1024" fill="url(#bg)" filter="url(#leather)"/>
<path filter="url(#shade)" fill-rule="evenodd" d="{GROOVE}"/>
<g clip-path="url(#islands)">
<rect width="1024" height="1024" fill="url(#bg)" filter="url(#leather)"/>
<rect width="1024" height="1024" fill="#04160e" fill-opacity="0.45"/>
</g>
<path filter="url(#walls)" fill-rule="evenodd" d="{GROOVE}"/>
<path filter="url(#rim)" fill-rule="evenodd" d="{GOLD}" fill="url(#leaf)"/>
</svg>
'''
open(sys.argv[1] if len(sys.argv) > 1 else "AppIcon.svg", "w").write(svg)
