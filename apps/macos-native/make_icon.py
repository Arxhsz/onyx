"""The Onyx icon in the shape and sizes macOS wants, from the iPhone's icon.png."""
import json, os
from PIL import Image, ImageDraw

HERE = os.path.dirname(os.path.abspath(__file__))
source = Image.open(os.path.join(HERE, "..", "ios-native", "HomeAgent", "Assets.xcassets", "OnyxIcon.appiconset", "icon.png")).convert("RGB")
big = Image.new("L", (4096, 4096), 0)
ImageDraw.Draw(big).rounded_rectangle((400, 400, 3696, 3696), 740, fill=255)  # 824 of 1024, Apple's margin
mask = big.resize((1024, 1024), Image.LANCZOS)
icon = Image.new("RGBA", (1024, 1024), (0, 0, 0, 0))
icon.paste(source.resize((824, 824), Image.LANCZOS), (100, 100))
icon.putalpha(mask)
folder = os.path.join(HERE, "Onyx", "Assets.xcassets", "OnyxIcon.appiconset")
os.makedirs(folder, exist_ok=True)
images = []
for points in (16, 32, 128, 256, 512):
    for scale in (1, 2):
        name = f"icon{points * scale}.png"
        icon.resize((points * scale,) * 2, Image.LANCZOS).save(os.path.join(folder, name))
        images.append({"filename": name, "idiom": "mac", "scale": f"{scale}x", "size": f"{points}x{points}"})
with open(os.path.join(folder, "Contents.json"), "w") as f:
    json.dump({"images": images, "info": {"author": "onyx", "version": 1}}, f, indent=1)
with open(os.path.join(HERE, "Onyx", "Assets.xcassets", "Contents.json"), "w") as f:
    json.dump({"info": {"author": "onyx", "version": 1}}, f)