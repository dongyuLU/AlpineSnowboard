from PIL import Image, ImageDraw, ImageFont, ImageFilter
import math
S=512
img=Image.new('RGBA',(S,S),(0,0,0,0))
# rounded square background gradient
bg=Image.new('RGBA',(S,S),(0,0,0,0)); px=bg.load()
for y in range(S):
    for x in range(S):
        t=y/S
        r=int(8+18*t); g=int(24+44*t); b=int(48+74*t)
        px[x,y]=(r,g,b,255)
mask=Image.new('L',(S,S),0); d=ImageDraw.Draw(mask); d.rounded_rectangle([8,8,S-8,S-8],radius=108,fill=255)
img.alpha_composite(Image.composite(bg,Image.new('RGBA',(S,S),(0,0,0,0)),mask))
d=ImageDraw.Draw(img,'RGBA')
# stars / snow dots
import random; random.seed(7)
for i in range(40):
    x=random.randint(40,472); y=random.randint(35,240); rr=random.choice([1,1,2,2,3]); d.ellipse([x-rr,y-rr,x+rr,y+rr],fill=(255,255,255,random.randint(50,140)))
# sun
for rad,alpha in [(72,18),(54,30),(40,55),(28,255)]:
    col=(255,214,152,alpha) if alpha<100 else (255,235,203,255)
    d.ellipse([382-rad,112-rad,382+rad,112+rad],fill=col)
# mountain layers
d.polygon([(20,420),(120,300),(180,350),(265,205),(342,330),(398,285),(492,420)],fill=(126,162,199,255))
d.polygon([(20,420),(120,300),(160,335),(205,285),(250,360),(265,205),(310,280),(344,255),(398,285),(440,350),(492,420)],fill=(42,80,121,255))
# snow cap
d.polygon([(215,290),(265,205),(302,270),(278,260),(260,282),(243,260)],fill=(247,251,255,255))
d.polygon([(100,340),(160,335),(180,350),(150,380)],fill=(240,247,255,255))
d.polygon([(380,330),(398,285),(425,350),(405,352)],fill=(240,247,255,255))
# slope snow foreground
d.polygon([(20,430),(250,350),(330,365),(492,420),(492,504),(20,504)],fill=(237,244,251,255))
# piste curve / boarder silhouette
d.line([(140,480),(220,432),(270,420),(320,442),(390,410),(450,430)],fill=(83,140,200,255),width=10,joint='curve')
# rider tiny silhouette on board
d.ellipse([278,368,302,392],fill=(17,24,33,255))
d.polygon([(268,390),(303,382),(305,398),(270,407)],fill=(242,134,46,255))
d.line([(278,452),(322,442)],fill=(17,24,33,255),width=11)
d.line([(282,394),(290,430)],fill=(17,24,33,255),width=11)
d.line([(300,390),(310,428)],fill=(17,24,33,255),width=11)
# border subtle
d.rounded_rectangle([8,8,S-8,S-8],radius=108,outline=(164,201,236,110),width=5)
img.save(r'E:\DSH\AlpineSnowboard\assets\icons\icon.png')
print('icon saved')
