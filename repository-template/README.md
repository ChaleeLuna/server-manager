# Web app template

โครงเว็บ React (Vite) + FastAPI ที่ deploy ด้วย server-manager ได้โดยไม่ต้องแก้ไฟล์

## เริ่มโปรเจ็กใหม่

**วิธีเร็วที่สุด:** บน server เปิด server-manager > Deploy > Apps > **Create app**
ระบบสร้าง repo, database, runner, deploy และเปิดออนไลน์ให้ แล้วค่อย `git clone` มาทำต่อ

**ทำเอง** (ไม่ต้องใช้ GitHub token):

1. **สร้าง repo:** GitHub > New repository > ช่อง *Repository template* เลือก `web-app-template`
   - ตั้งเป็น **Private**
   - ชื่อใช้ได้เฉพาะ a-z, 0-9 และ `-` ขึ้นต้นด้วยตัวอักษร ยาวไม่เกิน 31 ตัว เช่น `shop`
     เพราะชื่อ repo จะเป็นชื่อแอปบน server ด้วย
2. **เพิ่มแอปบน server:** server-manager > Deploy > Apps > Add app > From template
   ใส่ `ชื่อคุณ/shop` แล้วเลือกว่าจะเปิดสาธารณะหรือภายใน จะใช้ database ไหม และวาง token ของ runner
3. **push ขึ้น `main`** แล้วรอผลทาง Telegram

ถ้า server-manager ไม่ได้อยู่ที่ `/opt/server-manager` ให้เพิ่ม repository variable ชื่อ
`SERVER_MANAGER_DIR` (Settings > Secrets and variables > Actions > Variables)

### ตั้งค่าครั้งเดียวต่อ repo

Create app เปิดให้แล้ว ถ้าสร้าง repo เองต้องเปิดเอง เพราะ template คัดลอกการตั้งค่าของ GitHub มาไม่ได้:

- Settings > Advanced Security: เปิด **Dependabot alerts** และ **Dependabot security updates**

## พัฒนาบนเครื่องตัวเอง

ต้องมีแค่ Docker

```sh
docker compose up --build    # เว็บ http://localhost:5173  คู่มือ API http://localhost:8000/api/docs
scripts/check.sh             # ตรวจทุกอย่างก่อน commit
```

## อัปเดตความปลอดภัย

- Dependabot เปิด pull request ให้ทุกสัปดาห์ ถ้า `check` ผ่านก็ merge ได้
- merge แล้ว server จะ deploy เอง ถ้าเวอร์ชันใหม่พัง ระบบจะย้อนโค้ดกลับให้ (ไม่ย้อน database)
- หรือสั่ง AI ว่า: *"ทำ security update ตาม AGENTS.md"*

## ให้ AI ช่วย

กฎและขั้นตอนทั้งหมดอยู่ใน [AGENTS.md](AGENTS.md) และ [backend/AGENTS.md](backend/AGENTS.md) ซึ่ง Claude Code อ่านให้เองผ่าน `CLAUDE.md`
