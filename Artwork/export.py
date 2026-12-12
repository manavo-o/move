from PIL import Image
import sys
image=Image.frombytes('RGBA',(1500,1500),sys.stdin.buffer.read())
image.resize((900,900),Image.Resampling.LANCZOS).save('Move/Assets.xcassets/Equipment.imageset/Equipment.png')
