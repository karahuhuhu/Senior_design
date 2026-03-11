const express = require("express");
const cors = require("cors");
const mysql = require("mysql2/promise");

const app = express();
app.use(cors());
app.use(express.json());

// === 1) 改成你自己的 MySQL 密码 ===
const DB = {
    host: "127.0.0.1",
    user: "root",
    password: "root123", // <-- 改这里
    database: "baby_monitor",
};

let pool;

// 初始化数据库连接池
async function initDb() {
    pool = await mysql.createPool({
        ...DB,
        waitForConnections: true,
        connectionLimit: 10,
        queueLimit: 0,
    });

    // 1) users 表（你已经有）
    await pool.query(`
    CREATE TABLE IF NOT EXISTS users (
      id INT AUTO_INCREMENT PRIMARY KEY,
      name VARCHAR(64) NOT NULL,
      age_months INT NOT NULL,
      created_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP
    );
  `);

    // 2) sensor_logs 表：每10秒/每分钟都可以写一条
    await pool.query(`
    CREATE TABLE IF NOT EXISTS sensor_logs (
      id BIGINT AUTO_INCREMENT PRIMARY KEY,
      user_id INT NOT NULL,
      bpm INT NULL,
      temp_c DECIMAL(5,2) NULL,
      pose VARCHAR(16) NULL,
      recorded_at DATETIME NOT NULL,
      created_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
      INDEX idx_user_time (user_id, recorded_at),
      CONSTRAINT fk_user FOREIGN KEY (user_id)
        REFERENCES users(id)
        ON DELETE CASCADE
    );
  `);

    console.log("✅ MySQL connected & tables ready: users, sensor_logs");
}

// 健康检查（顺便检查 DB）
app.get("/health", async(req, res) => {
    try {
        const [rows] = await pool.query("SELECT NOW() AS now");
        res.json({ status: "ok", db_time: rows[0].now });
    } catch (e) {
        res.status(500).json({ status: "error", error: String(e) });
    }
});

// 新增用户（Flutter 提交 name + age_months）
app.post("/users", async(req, res) => {
    try {
        const { name, age_months } = req.body;

        if (!name || typeof name !== "string") {
            return res.status(400).json({ error: "name is required (string)" });
        }
        const age = Number(age_months);
        if (!Number.isFinite(age) || age < 0 || age > 60) {
            return res.status(400).json({ error: "age_months must be 0~60" });
        }

        const [result] = await pool.query(
            "INSERT INTO users (name, age_months) VALUES (?, ?)", [name.trim(), age]
        );

        // NOTE: Flutter 里我用的是 statusCode==200，为了兼容，这里返回 200
        res.json({ id: result.insertId, name: name.trim(), age_months: age });
    } catch (e) {
        console.error("❌ POST /users error:", e);
        res.status(500).json({ error: "server error" });
    }
});

// 查询用户列表（方便你验证）
app.get("/sensor-logs", async(req, res) => {
    try {
        const uid = Number(req.query.user_id);
        if (!Number.isFinite(uid)) {
            return res.status(400).json({ error: "user_id invalid" });
        }

        const [rows] = await pool.query(
            `SELECT id, user_id, bpm, temp_c, pose, recorded_at
             FROM sensor_logs
             WHERE user_id = ?
             ORDER BY recorded_at DESC
             LIMIT 50`, [uid]
        );

        res.json(rows);
    } catch (e) {
        console.error("❌ GET /sensor-logs error:", e);
        res.status(500).json({ error: "server error" });
    }
});

// ✅ 新增：写入传感器数据（Flutter 每10秒调用一次）
app.post("/sensor-logs", async(req, res) => {
    try {
        let { user_id, bpm, temp_c, pose, recorded_at } = req.body;

        const uid = Number(user_id);
        if (!Number.isFinite(uid)) {
            return res.status(400).json({ error: "user_id invalid" });
        }

        // bpm/temp 可以为空（比如 ESP32 暂时没给）
        const bpmInt = bpm === null || bpm === undefined ? null : Number(bpm);
        if (bpmInt !== null && !Number.isFinite(bpmInt)) {
            return res.status(400).json({ error: "bpm invalid" });
        }

        const tempNum = temp_c === null || temp_c === undefined ? null : Number(temp_c);
        if (tempNum !== null && !Number.isFinite(tempNum)) {
            return res.status(400).json({ error: "temp_c invalid" });
        }

        const poseStr =
            pose === null || pose === undefined ? null : String(pose).slice(0, 16);

        // recorded_at：Flutter 传 ISO 字符串，或者你也可以不传
        let dt = new Date();
        if (recorded_at) {
            const t = new Date(recorded_at);
            if (!Number.isNaN(t.getTime())) dt = t;
        }

        // 转 MySQL DATETIME: YYYY-MM-DD HH:mm:ss
        const pad2 = (n) => String(n).padStart(2, "0");
        const mysqlDate =
            `${dt.getFullYear()}-${pad2(dt.getMonth() + 1)}-${pad2(dt.getDate())} ` +
            `${pad2(dt.getHours())}:${pad2(dt.getMinutes())}:${pad2(dt.getSeconds())}`;

        await pool.query(
            `INSERT INTO sensor_logs (user_id, bpm, temp_c, pose, recorded_at)
       VALUES (?, ?, ?, ?, ?)`, [uid, bpmInt === null ? null : Math.round(bpmInt), tempNum, poseStr, mysqlDate]
        );

        res.json({ ok: true });
    } catch (e) {
        console.error("❌ POST /sensor-logs error:", e);
        res.status(500).json({ error: "server error" });
    }
});

// ✅ 可选：快速查看某个 user 最新的 20 条记录
app.get("/sensor-logs/:userId", async(req, res) => {
    try {
        const uid = Number(req.params.userId);
        if (!Number.isFinite(uid)) {
            return res.status(400).json({ error: "userId invalid" });
        }

        const [rows] = await pool.query(
            `SELECT id, user_id, bpm, temp_c, pose, recorded_at
       FROM sensor_logs
       WHERE user_id = ?
       ORDER BY recorded_at DESC
       LIMIT 20`, [uid]
        );

        res.json(rows);
    } catch (e) {
        console.error("❌ GET /sensor-logs/:userId error:", e);
        res.status(500).json({ error: "server error" });
    }
});

const PORT = 3000;

initDb()
    .then(() => {
        app.listen(PORT, "0.0.0.0", () => {
            console.log(`✅ Backend running: http://0.0.0.0:${PORT}`);
        });
    })
    .catch((e) => {
        console.error("❌ Failed to init DB:", e.message);
        process.exit(1);
    });