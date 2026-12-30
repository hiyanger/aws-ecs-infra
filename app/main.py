"""コーヒー派かお茶派かを投票するアプリ。

票はAuroraに保存し、集計結果はValkeyに短い時間だけ置く（CACHE_HOST が未設定ならAuroraだけで動く）。

GET  /           投票画面
GET  /api/votes  集計結果と、それをどこから読んだか
POST /api/votes  1票入れる。例: {"choice": "coffee"}

GET  /healthz    ALBのヘルスチェック（DBには接続しない）
GET  /db         Auroraへの接続確認
GET  /cache      Valkeyへの接続確認（CACHE_HOST が未設定なら404）
"""

import json
import os
import signal
import socket
import threading
import time
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

import pymysql
import valkey

RDS_CA_PATH = os.environ.get("RDS_CA_PATH", "/app/global-bundle.pem")
INDEX_HTML = Path(__file__).with_name("index.html").read_bytes()

CHOICES = ("coffee", "tea")
CACHE_KEY = "votes"
CACHE_SECONDS = 30
MAX_BODY_BYTES = 1000


def log(**fields):
    print(json.dumps(fields, ensure_ascii=False), flush=True)


# --- 接続 ---


def connect_db():
    return pymysql.connect(
        host=os.environ["DB_HOST"],
        user=os.environ["DB_USERNAME"],
        password=os.environ["DB_PASSWORD"],
        database=os.environ["DB_NAME"],
        ssl={"ca": RDS_CA_PATH},  # サーバー証明書とホスト名も検証する
        # 停止中のAuroraは、接続を受けてから応答するまでに時間がかかるため、どちらも長めに待つ
        connect_timeout=40,
        read_timeout=40,
        autocommit=True,
    )


def connect_cache():
    return valkey.Valkey(
        host=os.environ["CACHE_HOST"],
        port=6379,
        ssl=True,  # サーバー証明書とホスト名も検証する
        ssl_check_hostname=True,
        socket_connect_timeout=5,
        socket_timeout=5,
        decode_responses=True,
    )


# --- 投票 ---


def use_cache(action):
    """キャッシュを使う。未設定や故障のときはNoneを返し、Auroraだけで動き続ける。"""
    if not os.environ.get("CACHE_HOST"):
        return None
    try:
        with connect_cache() as cache:
            return action(cache)
    except Exception as error:
        log(level="error", check="cache", error=repr(error))
        return None


def prepare_table(cursor):
    cursor.execute(
        "CREATE TABLE IF NOT EXISTS vote_counts ("
        "choice VARCHAR(20) PRIMARY KEY, total INT UNSIGNED NOT NULL)"
    )


def add_vote(choice):
    with connect_db() as connection, connection.cursor() as cursor:
        prepare_table(cursor)
        cursor.execute(
            "INSERT INTO vote_counts (choice, total) VALUES (%s, 1) "
            "ON DUPLICATE KEY UPDATE total = total + 1",
            (choice,),
        )
    # 古い集計結果を消し、次に読むときAuroraから取り直す
    use_cache(lambda cache: cache.delete(CACHE_KEY))


def read_votes():
    """集計結果と、どこから読んだかを返す。"""
    cached = use_cache(lambda cache: cache.get(CACHE_KEY))
    if cached:
        return json.loads(cached), "cache"

    with connect_db() as connection, connection.cursor() as cursor:
        prepare_table(cursor)
        cursor.execute("SELECT choice, total FROM vote_counts")
        totals = dict(cursor.fetchall())
    votes = {choice: totals.get(choice, 0) for choice in CHOICES}
    use_cache(lambda cache: cache.set(CACHE_KEY, json.dumps(votes), ex=CACHE_SECONDS))
    return votes, "db"


# --- 接続確認 ---


def check_db():
    started = time.monotonic()
    with connect_db() as connection, connection.cursor() as cursor:
        cursor.execute("SELECT 1")
        cursor.fetchone()
    return round((time.monotonic() - started) * 1000)


def check_cache():
    """値を書き、同じ値を読めるか確かめる。"""
    started = time.monotonic()
    key = f"check:{uuid.uuid4()}"
    with connect_cache() as cache:
        cache.set(key, "hello", ex=60)
        if cache.get(key) != "hello":
            raise RuntimeError("書いた値を読めませんでした")
    return round((time.monotonic() - started) * 1000)


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        path = self.path.split("?", 1)[0]
        if path == "/":
            self.respond_bytes(200, INDEX_HTML, "text/html; charset=utf-8")
        elif path == "/api/votes":
            self.respond_votes()
        elif path == "/healthz":
            self.respond(200, {"status": "ok"})
        elif path == "/db":
            self.respond_check("db", check_db)
        elif path == "/cache":
            if os.environ.get("CACHE_HOST"):
                self.respond_check("cache", check_cache)
            else:
                self.respond(404, {"cache": "not configured"})
        else:
            self.respond(404, {"error": "not found"})

    def do_POST(self):
        if self.path.split("?", 1)[0] != "/api/votes":
            self.respond(404, {"error": "not found"})
            return
        try:
            length = int(self.headers.get("Content-Length", "0"))
            if not 0 < length <= MAX_BODY_BYTES:
                raise ValueError("invalid length")
            choice = json.loads(self.rfile.read(length))["choice"]
            if choice not in CHOICES:
                raise ValueError("unknown choice")
        except (ValueError, KeyError, TypeError):
            self.respond(400, {"error": "bad request"})
            return
        self.respond_votes(choice)

    def respond_votes(self, choice=None):
        try:
            if choice:
                add_vote(choice)
            started = time.monotonic()
            votes, source = read_votes()
            elapsed_ms = round((time.monotonic() - started) * 1000)
        except Exception as error:
            log(level="error", check="votes", error=repr(error))
            self.respond(503, {"error": "votes unavailable"})
        else:
            self.respond(
                200,
                {
                    "votes": votes,
                    "source": source,
                    "elapsed_ms": elapsed_ms,
                    "task": socket.gethostname(),
                },
            )

    def respond_check(self, name, check):
        try:
            elapsed_ms = check()
        except Exception as error:
            # 詳細はログにだけ出し、利用者には返さない
            log(level="error", check=name, error=repr(error))
            self.respond(503, {name: "error"})
        else:
            self.respond(200, {name: "ok", "elapsed_ms": elapsed_ms})

    def respond(self, status, body):
        self.respond_bytes(status, json.dumps(body).encode(), "application/json")

    def respond_bytes(self, status, payload, content_type):
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)

    def log_request(self, code="-", size="-"):
        # 不正なリクエストでは path が設定されないことがある
        path = getattr(self, "path", None)
        if path != "/healthz":
            log(level="info", method=self.command, path=path, status=int(code))

    def log_message(self, format, *args):
        log(level="warning", message=format % args)


def main():
    server = ThreadingHTTPServer(("", int(os.environ.get("PORT", "8080"))), Handler)
    # ECSの停止通知（SIGTERM）を受けたらすぐ終了する
    signal.signal(
        signal.SIGTERM,
        lambda *_: threading.Thread(target=server.shutdown).start(),
    )
    log(level="info", message="started", port=server.server_port)
    server.serve_forever()


if __name__ == "__main__":
    main()
