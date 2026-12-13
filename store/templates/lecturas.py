"""Build bilingual Lecturas graphics from original app captures with Pillow."""
from pathlib import Path
from PIL import Image, ImageFont, ImageDraw, ImageFilter, ImageOps
import json

root = Path(__file__).resolve().parents[1]
app = root / "lecturas"
fonts = root.parent / "lecturas/shared/fonts"
icon = Image.open(root.parent / "lecturas/shared/icon/icon-1024.png").convert("RGBA")
ink, paper, coral, lake = "#1c2731", "#faf5e7", "#ff7453", "#173b40"
copy = {
    "sticky": (("Una idea.\nUna nota.", "Deja una nota adhesiva en la página."),
               ("One thought.\nOne note.", "Stick a thought to the page.")),
    "notes": (("Espacio para\npensar.", "Escribe a mano junto al libro."),
              ("Room to\nthink.", "Write by hand beside the book.")),
    "trace": (("Trazo a\ntrazo.", "Calca sobre una hoja transparente."),
              ("Line by\nline.", "Trace on a transparent sheet.")),
    "search": (("Esa frase\nque leíste.", "Busca en el texto de tus libros."),
               ("That line\nyou read.", "Search the text of your books.")),
}
devices = {
    "ipad": (2752,2064,["sticky","trace","search"]),
    "mac": (2880,1800,["notes","sticky"]),
    "android-phone": (1080,1920,["sticky","notes"]),
    "android-seven": (1200,1920,["sticky","notes"]),
    "android-ten": (1600,2560,["notes","sticky"]),
}
folders = {"android-phone":"phoneScreenshots","android-seven":"sevenInchScreenshots","android-ten":"tenInchScreenshots"}
def font(size, serif=False, italic=False):
    name = "STIXTwoText-Italic-Variable.ttf" if italic else "STIXTwoText-SemiBold.ttf" if serif else "Inter-Medium.ttf"
    return ImageFont.truetype(str(fonts/name), int(size))
def save(im, p):
    p.parent.mkdir(parents=True,exist_ok=True)
    im.save(p,optimize=True)
def label(d,xy,text,size,limit,color,serif=False,italic=False,anchor="lt"):
    f=font(size,serif,italic)
    while d.textlength(text,font=f)>limit and size>12:
        size-=2
        f=font(size,serif,italic)
    d.text(xy,text,font=f,fill=color,anchor=anchor)
def mount(im,shot,rect):
    x,y,w,h=rect
    raw=Image.open(app/"raw"/shot).convert("RGB")
    picture=ImageOps.contain(raw,(int(w),int(h)),Image.Resampling.LANCZOS)
    w,h=picture.size
    x,y=int(x-w/2),int(y-h/2)
    r=int(min(w,h)*.028)
    mask=Image.new("L",(w,h))
    ImageDraw.Draw(mask).rounded_rectangle((0,0,w-1,h-1),radius=r,fill=255)
    drop=Image.new("L",im.size)
    drop.paste(mask,(x,y+int(h*.024)))
    im.paste("#12151e",(0,0,*im.size),drop.filter(ImageFilter.GaussianBlur(h*.021)).point(lambda i: int(i*.29)))
    im.paste(picture,(x,y),mask)
def render(plat,idx,key,es):
    w,h,_=devices[plat]
    portrait=h>w
    dark=key in ("notes","trace")
    bg,fg,accent=(lake,paper,"#ffd86d") if dark else (paper,ink,"#af3825")
    im=Image.new("RGB",(w,h),bg)
    d=ImageDraw.Draw(im)
    unit=min(w,h)
    for j in range(1,22):
        y=h*j/21
        d.line((0,y,w,y),fill="#214448" if dark else "#eee9da",width=max(1,int(unit*.001)))
    x=int(w*.057)
    d.rectangle((x,0,x+unit*.056,h*.075),fill=coral)
    d.polygon([(x,h*.075),(x+unit*.028,h*.057),(x+unit*.056,h*.075)],fill=bg)
    label(d,(x+unit*.075,h*.029),"LECTURAS   /   PDF + EPUB",unit*.021,w*.55,fg)
    label(d,(w-x,h*.029),f"0{idx}    /    0{len(devices[plat][2])}",unit*.021,w*.19,fg,anchor="rt")
    title,sub=copy[key][0 if es else 1]
    a,b=title.splitlines()
    y=h*(.113 if portrait else .294)
    fs=unit*(.135 if portrait else .112)
    limit=w*(.89 if portrait else .35)
    label(d,(x,y),a,fs,limit,fg,True)
    label(d,(x,y+fs*.96),b,fs*1.10,limit,accent,True,True)
    if portrait:
        label(d,(x,h*.31),sub,unit*.043,limit,fg)
    else:
        label(d,(x,h*.62),sub,unit*.032,limit,fg)
    src=plat
    if plat in folders: src="android" if key=="sticky" else "phone" if plat=="android-phone" else "tablet"
    shot=f"{src}-{key}.png"
    bounds=(.5*w,.637*h,.89*w,.49*h) if portrait else (.692*w,.515*h,.557*w,.755*h)
    mount(im,shot,bounds)
    d.line((x,h*.927,w-x,h*.927),fill=fg,width=2)
    label(d,(x,h*.949),"MOCHILA",unit*.023,w*.35,fg)
    label(d,(w-x,h*.949),"LECTURA SIN CONEXIÓN" if es else "OFFLINE READING",unit*.021,w*.54,fg,anchor="rt")
    return im,shot
def graphic(es):
    im=Image.new("RGB",(1024,500),lake)
    d=ImageDraw.Draw(im)
    for j in range(1,14): d.line((0,j*38,1024,j*38),fill="#25484b")
    label(d,(54,65),"MOCHILA    /    03",22,530,paper)
    label(d,(48,147),"Lecturas",144,600,paper,True)
    label(d,(55,325),"Libros y apuntes" if es else "Books and notes",63,574,"#ffcf68",True,True)
    thumb=icon.resize((280,280),Image.Resampling.LANCZOS)
    mask=Image.new("L",thumb.size)
    ImageDraw.Draw(mask).rounded_rectangle((0,0,279,279),radius=63,fill=255)
    im.paste(thumb,(685,110),mask)
    return im
def main():
    platforms={}
    for es in [False,True]:
        apple=app/"appstore"/("es-MX" if es else "en-US")/"screenshots"
        play=app/"playstore"/("es-419" if es else "en-US")/"images"
        save(icon.resize((512,512),Image.Resampling.LANCZOS),play/"icon.png")
        save(graphic(es),play/"featureGraphic.png")
        for plat,(w,h,keys) in devices.items():
            entries=[]
            for i,key in enumerate(keys,1):
                im,shot=render(plat,i,key,es)
                name=f"{i:02}-{key}"
                out=play/folders[plat]/(name+".png") if plat in folders else apple/(("ipad13" if plat=="ipad" else "mac")+"_"+name+".png")
                save(im,out)
                entry={"id":name,"shot":"raw/"+shot}
                for lang,(head,sub) in zip(["es","en"],copy[key]):
                    entry[lang]={"headline":head.replace("\n"," "),"subline":sub}
                entries.append(entry)
            platforms[plat]=entries
    (app/"captions.json").write_text(json.dumps({"platforms":platforms},indent=2,ensure_ascii=False)+"\n")
if __name__=="__main__": main()
