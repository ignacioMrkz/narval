# Fuente "Parpadeo": la ultima cifra del reloj es un bloque lleno si es par y nada si es impar.
import sys
from fontTools.fontBuilder import FontBuilder
from fontTools.pens.ttGlyphPen import TTGlyphPen
D=["zero","one","two","three","four","five","six","seven","eight","nine"]
order=[".notdef","space","colon","hidden"]+D
def box():
    p=TTGlyphPen(None); p.moveTo((0,0)); p.lineTo((0,1000)); p.lineTo((1000,1000)); p.lineTo((1000,0)); p.closePath(); return p.glyph()
empty=lambda: TTGlyphPen(None).glyph()
fb=FontBuilder(1000,isTTF=True); fb.setupGlyphOrder(order)
fb.setupCharacterMap({32:"space",58:"colon",**{48+i:n for i,n in enumerate(D)}})
fb.setupGlyf({g:(box() if g in D and D.index(g)%2==0 else empty()) for g in order})
fb.setupHorizontalMetrics({g:((1000 if g in D else 0),0) for g in order})
fb.setupHorizontalHeader(ascent=1000,descent=0)
fb.setupNameTable({"familyName":"Parpadeo","styleName":"Regular","psName":"Parpadeo","uniqueFontIdentifier":"Parpadeo","fullName":"Parpadeo"})
fb.setupOS2(sTypoAscender=1000,sTypoDescender=0,sTypoLineGap=0,usWinAscent=1000,usWinDescent=0); fb.setupPost()
d=" ".join(D)
fb.addOpenTypeFeatures(f"lookup H {{ sub [{d}] by hidden; }} H; feature ccmp {{ sub [{d}]' lookup H [{d} colon]; }} ccmp;")
fb.save(sys.argv[1])
