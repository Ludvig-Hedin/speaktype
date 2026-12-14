// Original low-resolution reaction sprites. Run with Node and ImageMagick 7.
// Drawing at 64px and scaling with nearest neighbours keeps every pixel sharp.
import { execFileSync } from 'node:child_process'
import { mkdirSync } from 'node:fs'
import { fileURLToPath } from 'node:url'

const target = fileURLToPath(new URL('../Keyboard/Reactions/', import.meta.url))
const moods = ['thumbs-up', 'big-eyes', 'laugh', 'bored', 'love', 'facepalm', 'cool', 'wink', 'shocked', 'party']
const ink = 0x210f23, brown = 0x723417, white = 0xfffef3, blue = 0x9ca7ce, light = 0xdfe7fc
const pink = 0xff6394, red = 0xe82048, orange = 0xff8a30, yellow = 0xffec32, ice = 0x5ceaff
let data, cx, cy

// Sprite coordinates are relative to the centre of the face.
function dot(x, y, color) {
  const u = Math.round(x + cx), v = Math.round(y + cy)
  if (u < 0 || u >= 64 || v < 0 || v >= 64) return
  data.writeUInt32BE(color * 256 + 255, (v * 64 + u) * 4)
}
function oval(x, y, w, h, color) {
  for (let j = -h; j <= h; j++) for (let i = -w; i <= w; i++) {
    if ((i / (w + 0.3)) ** 2 + (j / (h + 0.3)) ** 2 <= 1) dot(x + i, y + j, color)
  }
}
function line(color, points, thickness = 0) {
  for (let k = 2; k < points.length; k += 2) {
    const [x,y,a,b] = points.slice(k-2,k+2)
    const n = Math.max(1, Math.abs(x-a), Math.abs(y-b))
    for (let i = 0; i <= n; i++) {
      const px = x + (a-x)*i/n, py = y + (b-y)*i/n
      if (thickness) oval(px,py,thickness,thickness,color)
      else dot(px,py,color)
    }
  }
}
function poly(color, points) {
  const ys = points.filter((_,i) => i%2)
  for (let y = Math.min(...ys); y <= Math.max(...ys); y++) {
    const intersections = []
    for (let i = 0; i < points.length; i += 2) {
      const j = (i + 2) % points.length
      const x1 = points[i], y1 = points[i+1], x2 = points[j], y2 = points[j+1]
      if ((y1 <= y && y < y2) || (y2 <= y && y < y1)) intersections.push(x1 + (y-y1)*(x2-x1)/(y2-y1))
    }
    intersections.sort((a,b) => a-b)
    for (let i = 0; i < intersections.length; i += 2)
      for (let x = Math.round(intersections[i]); x <= intersections[i+1]; x++) dot(x,y,color)
  }
  line(color,[...points,...points.slice(0,2)])
}
function star(x,y,r,color = white) {
  for (let i = -r; i <= r; i++) {
    const span = i === 0 ? r : Math.floor(r / (Math.abs(i) * 2.8))
    for (let j = -span; j <= span; j++) dot(x+j,y+i,color)
  }
}
function face() {
  const ramp = [0xfffe99, 0xfffa5b, 0xffef32, 0xffdf14, 0xffc900, 0xffad00, 0xff8b00, 0xf36311, 0xc13e15]
  for (let y = -25; y <= 25; y++) for (let x = -25; x <= 25; x++) {
    const r = Math.hypot(x,y)
    if (r > 25.25) continue
    const l = Math.hypot(x+8,y+12) / 10 + Math.pow(r/24,4) * 4.5
    dot(x,y, r > 23.6 ? ink : ramp[Math.floor(l + ((x+y)&1) * 0.22)])
  }
  line(white, [-16,-12,-12,-16,-7,-18],1)
  oval(-3,-19,1,1,white)
  line(0xffc137, [12,18,16,15,19,10])
}
function eye(x,y,w,h,look = 0,lift = 0) {
  oval(x,y,w+1,h+1,ink)
  oval(x,y,w,h,blue)
  oval(x-1,y-1,w-1,h-1,white)
  const pupil = w >= 9 ? 5 : 3
  oval(x+look,y+lift,pupil,pupil+1,ink)
  oval(x+look-1,y+lift-2,1,1,white)
  dot(x+look+1,y+lift+1,ice)
}
function cheeks() {
  for (const x of [-16,16]) {
    oval(x,5,4,2,orange)
    for (const i of [-2,1]) line(0xe65a38, [x+i,6,x+i+1,4])
  }
}
function grin() {
  poly(ink,[-15,5,-11,7,0,8,11,7,15,5,12,12,6,17,0,18,-6,17,-12,12])
  poly(white,[-12,8,-5,9,5,9,12,8,9,11,4,12,-4,12,-9,11])
  poly(pink,[-6,15,0,14,6,15,3,16,-3,16])
  for (const x of [-14,14]) line(ink,[x-1,4,x+1,4],1)
}
function heart(x,y,s) {
  for (const [r,color] of [[s+1,ink],[s,red]]) {
    oval(x-r,y,r,r,color)
    oval(x+r,y,r,r,color)
    poly(color,[x-r*2,y,x+r*2,y,x+r*2-1,y+r,x,y+2*r+1,x-r*2+1,y+r])
  }
  oval(x-s,y-1,1,1,pink)
  dot(x-s,y-2,white)
}
function glove(x,y,up) {
  const ox = cx, oy = cy
  cx += x
  cy += y
  if (up) {
    const path = [-7,-2,-3,-6,-2,-14,0,-16,3,-15,4,-12,3,-5,9,-5,11,-3,10,5,7,9,0,10,-7,7,-9,4]
    line(ink,[...path,...path.slice(0,2)],1)
    poly(light,path)
    poly(white,[-7,-1,-2,-5,-1,-14,1,-15,2,-13,1,-4,9,-4,9,3,5,7,-4,6])
    for (let i=0;i<3;i++) {
      const a = i*4
      line(ink,[10-i,a-1,5-i,a-1,3-i,a-2])
      line(blue,[8-i,a-2,5-i,a-2])
    }
    line(ink,[-1,-4,2,-3,1,1,-2,3])
    line(ink,[-10,-2,-9,4,-6,9],3)
    line(blue,[-10,-2,-9,4,-6,9],2)
    line(white,[-10,-2,-9,3,-7,6],1)
  } else {
    for (const [r,c] of [[4,ink],[3,blue],[2,white]]) {
      for (let i=0;i<4;i++) line(c,[-8+i*5,3,-11+i*5,-11-[0,4,2,-2][i]],r)
      line(c,[7,6,13,-2],r)
      oval(0,4,7+r,7+r,c)
    }
    for (let i=0;i<3;i++) line(ink,[-8+5*i,-9,-6+5*i,-1])
    line(blue,[8,1,5,4,5,7])
    line(ink,[-5,13,6,13],3)
    line(blue,[-5,13,6,13],2)
    line(white,[-5,12,6,12],1)
  }
  cx = ox
  cy = oy
}
function tear(x,y) {
  poly(0x1962c9,[x,y-6,x+4,y,x+3,y+3,x,y+4,x-3,y+3,x-4,y])
  oval(x,y,3,3,ice)
  line(white,[x-2,y,x,y-3])
}
function frame(mood, t) {
  data = Buffer.alloc(64*64*4)
  const wave = Math.sin(2*Math.PI*t/12)
  const bounce = Math.round(wave*2), beat = Math.round(Math.cos(4*Math.PI*t/12)*2)
  cx = mood === 'thumbs-up' ? 26 : 31
  cy = mood === 'party' ? 37 : 32 + (mood === 'laugh' ? beat : bounce)
  face()
  switch (mood) {
    case 'thumbs-up':
      eye(-8,-5,6,8,1)
      eye(6,-5,6,8,-1)
      grin()
      glove(24,12+beat,true)
      star(28,-11,4+beat,yellow)
      break
    case 'big-eyes':
      cheeks()
      for (const side of [-1,1]) {
        eye(11*side,-5,10,12,side*-2,-1+bounce)
        star(9*side+2,-4+bounce,2)
      }
      line(ink,[-6,11,-3,14,2,14,6,10],1)
      star(-23,-19,3+bounce,yellow)
      star(21,-22,4-bounce,yellow)
      break
    case 'laugh':
      for (const d of [-1,1]) {
        line(ink,[d*15,-11,d*6,-5,d*15,-3],1)
        tear(d*(21+beat),2+(t%6)*3)
      }
      oval(0,9,13,10+beat,ink)
      oval(0,13+beat,8,4,pink)
      line(red,[0,10+beat,0,12+beat])
      poly(white,[-10,4-beat,-8,2-beat,8,2-beat,10,4-beat,6,6-beat,-6,6-beat])
      break
    case 'bored':
      for (const d of [-1,1]) {
        const x = 9*d
        eye(x,-4,7,7,bounce,-1)
        poly(0xffb400,[x-7,-7,x-5,-10,x,-11,x+5,-10,x+7,-7,x+7,-4,x-7,-4])
        line(ink,[x-7,-4,x+7,-4],1)
        line(brown,[x-6,-13,x+5,-13])
      }
      line(ink,[-9,12,-6,10,9,10],1)
      for (let i=0;i<2;i++) {
        const x=17+i*6, y=-12-i*8-Math.floor(t/3), r=3+i
        line(ink,[x-r,y-r,x+r,y-r,x-r,y+r,x+r,y+r],1)
        line(white,[x-r,y-r,x+r,y-r,x-r,y+r,x+r,y+r])
      }
      break
    case 'love':
      cheeks()
      heart(-10,-8,t%6 === 1 ? 5 : 4)
      heart(10,-8,t%6 === 1 ? 5 : 4)
      grin()
      heart(22,-20-bounce,3)
      break
    case 'facepalm':
      line(ink,[-17,-9,-8,-6,-5,-7],1)
      line(ink,[7,-7,11,-6,16,-8],1)
      line(ink,[-12,13,-7,10,8,10,12,13],1)
      tear(-21,-10+bounce)
      glove(5,8+Math.round(3*wave),false)
      break
    case 'cool':
      for (const d of [-1,1]) {
        poly(ink,[0,-9,22*d,-10,21*d,-4,18*d,2,14*d,4,7*d,4,3*d,1,0,-6])
        poly(0x4d4090,[4*d,-7,19*d,-8,17*d,-3,5*d,-3])
        const x = 12*d+bounce
        line(ice,[x,-7,x-5,-1])
        line(white,[x+3,-7,x-2,-1])
      }
      line(ink,[-10,9,-4,12,4,12,11,8],1)
      star(14,-7,4+beat)
      break
    case 'wink':
      cheeks()
      eye(-8,-5,6,8,2)
      if (t===5 || t===6) eye(9,-5,6,8,-1)
      else line(ink,[4,-4,9,-7,15,-5],1)
      line(ink,[4,-13,11,-15,16,-13])
      line(ink,[-10,9,-6,12,1,12,8,8,10,6],1)
      heart(23,1-t*2,3)
      break
    case 'shocked':
      for (const d of [-1,1]) {
        eye(d*9,-6,7,8,0,0)
        line(ink,[d*4,-16,d*9,-19,d*14,-18],1)
      }
      oval(0,12,7,7+beat,ink)
      oval(0,15+beat,4,2,red)
      tear(20,-12+bounce)
      break
    case 'party':
      cheeks()
      for (const d of [-1,1]) line(ink,[d*4,-3,d*8,-7,d*11,-7,d*15,-3],1)
      oval(1,10,5,4,ink)
      const reach = 20 + Math.round(7*wave)
      line(ink,[3,10,reach,14,reach,10,reach-2,10],3)
      line(ice,[3,10,reach,14,reach,10,reach-2,10],2)
      for (let x=6;x<reach-2;x+=5) line(0x2767db,[x,9+Math.round(4*x/reach),x-1,12+Math.round(4*x/reach)],1)
      poly(ink,[-20,-13,-13,-34,3,-21,-4,-16,-15,-12])
      poly(0x933cf0,[-18,-14,-13,-32,1,-21,-6,-17])
      line(pink,[-14,-26,-8,-27],1)
      line(ice,[-16,-19,-3,-23],1)
      oval(-13,-33,3,3,red)
      for (let i=0;i<9;i++) {
        const x=(i%2 ? -1 : 1)*(20+i%3*3), y=(i*17+t*3)%48-33
        line([ice,pink,0x6eed5f][i%3],[x,y,x+bounce,y+2],1)
      }
      break
  }
  return data
}

mkdirSync(target, {recursive:true})
for (const mood of moods) {
  const frames = Array.from({length:12},(_,i) => frame(mood,i))
  const raw = ['-size','64x64','-depth','8','rgba:-','-sample','300%']
  const base = target + 'retro-' + mood
  execFileSync('magick',[...raw,'-strip','PNG8:'+base+'.png'],{input:frames[0]})
  execFileSync('magick',['-delay','9','-dispose','background',...raw,'-loop','0',base+'.gif'],{input:Buffer.concat(frames)})
}
