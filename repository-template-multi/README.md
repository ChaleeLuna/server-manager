# Web app template หลาย frontend

โครงเว็บ React (Vite) หลายเว็บใน repo เดียว ใช้ backend FastAPI ตัวเดียวกัน และ deploy ด้วย server-manager
ได้โดยไม่ต้องแก้ไฟล์ แต่ละเว็บเลือกเองได้ว่าใครเปิดได้

| เว็บ | โฟลเดอร์ | เหมาะกับ |
|---|---|---|
| `web` (เว็บหลัก) | `frontends/web` | หน้าที่ลูกค้าใช้ |
| `admin` | `frontends/admin` | หน้าที่ทีมใช้ภายใน |

## เริ่มโปรเจ็กใหม่

**วิธีเร็วที่สุด:** บน server เปิด server-manager > Deploy > Apps > **Create app** แล้วเลือก
*Several React sites* ระบบจะถามทีละเว็บว่าใครเปิดได้ แล้วสร้าง repo, database, runner และ deploy ให้

**ทำเอง** (ไม่ต้องใช้ GitHub token):

1. **สร้าง repo:** GitHub > New repository > ช่อง *Repository template* เลือก `web-app-template-multi`
   - ตั้งเป็น **Private**
   - ชื่อใช้ได้เฉพาะ a-z, 0-9 และ `-` ขึ้นต้นด้วยตัวอักษร ยาวไม่เกิน 31 ตัว เช่น `shop`
     เพราะชื่อ repo จะเป็นชื่อแอปบน server ด้วย
2. **เพิ่มแอปบน server:** server-manager > Deploy > Apps > Add app > From template
3. **push ขึ้น `main`** แล้วรอผลทาง Telegram

ถ้า server-manager ไม่ได้อยู่ที่ `/opt/server-manager` ให้เพิ่ม repository variable ชื่อ
`SERVER_MANAGER_DIR` (Settings > Secrets and variables > Actions > Variables)

ถ้าสร้าง repo เอง ให้เปิดใน Settings > Advanced Security ด้วย: **Dependabot alerts** และ
**Dependabot security updates** (Create app เปิดให้แล้ว)

## ใครเปิดเว็บไหนได้

เลือกบน server ที่ Deploy > Apps > Edit app > **Mode and hostname** ไม่ได้อยู่ใน repo นี้

| โหมด | ใครเปิดได้ | เรียก `/api/internal/` ได้ไหม |
|---|---|---|
| public | ทุกคน ผ่าน Cloudflare | ไม่ได้ (404) |
| private | เฉพาะคนใน Tailscale | ได้ |
| none | เฉพาะบน server | ไม่ได้ (404) |

**ข้อควรระวัง:**

- API ที่ใช้เฉพาะภายในต้องอยู่ใต้ `/api/internal/` เท่านั้น API อื่นใต้ `/api/` เรียกผ่านเว็บ public ได้เสมอ
  แม้มีแค่หน้า admin ที่ใช้
- การกันนี้ไม่ใช่ระบบ login ใครที่เปิดเว็บ private ได้ก็เรียก API ภายในได้

## พัฒนาบนเครื่องตัวเอง

ต้องมีแค่ Docker

```sh
docker compose up --build    # web http://localhost:5173  admin http://localhost:5174  คู่มือ API http://localhost:8000/api/docs
scripts/check.sh             # ตรวจทุกอย่างก่อน commit
```

## เพิ่มหรือลบเว็บ

- **เพิ่ม:** คัดลอกโฟลเดอร์ `frontends/web` เป็นชื่อใหม่ แล้วเพิ่ม service ชื่อเดียวกันในไฟล์ compose ทั้งสอง
  เว็บใหม่จะยังไม่มีใครเปิดได้จนกว่าคุณจะเลือกโหมดบน server
- **ลบ:** ลบโฟลเดอร์และ service ของเว็บนั้น ที่อยู่ของเว็บจะถูกปิดหลัง deploy ครั้งถัดไป แต่ต้องมี `web` เสมอ
- **ไม่ใช้ backend:** ลบ `backend/` กับ service ของมัน และเปลี่ยน label ของทุกเว็บเป็น `"8080/"`

ขั้นตอนละเอียดอยู่ใน [AGENTS.md](AGENTS.md) หัวข้อ *Add, remove* หรือสั่ง AI ได้เลย เช่น
*"เพิ่มเว็บชื่อ docs ตาม AGENTS.md"*

push ครั้งเดียวจะ deploy ทุกเว็บพร้อมกัน ถ้าเว็บใดไม่ผ่านการตรวจ ระบบจะย้อนกลับทั้งชุด

## อัปเดตความปลอดภัย

- Dependabot เปิด pull request ให้ทุกสัปดาห์ ถ้า `check` ผ่านก็ merge ได้
- merge แล้ว server จะ deploy เอง ถ้าเวอร์ชันใหม่พัง ระบบจะย้อนโค้ดกลับให้ (ไม่ย้อน database)
- หรือสั่ง AI ว่า: *"ทำ security update ตาม AGENTS.md"*

## ให้ AI ช่วย

กฎและขั้นตอนทั้งหมดอยู่ใน [AGENTS.md](AGENTS.md) และ [backend/AGENTS.md](backend/AGENTS.md) ซึ่ง Claude Code อ่านให้เองผ่าน `CLAUDE.md`
