#!/usr/bin/env python3
"""飞扬娘本地聊天插件的双模式入口。

1. 动作模式：`--request <file>` —— 兼容宿主 v0.1.0 的 actions 契约：
   启动独立聊天窗口（app/feiyang_pet.exe），输出一条 result 后退出。
2. 对话服务模式：不带 --request —— 遵循上游插件协议 v1 的
   `capabilities: ["chat"]`「对话服务契约」：常驻进程，stdin/stdout 双向 NDJSON。
   由本进程管理随 DLC 安装的 llama.cpp 运行时（只监听 127.0.0.1）。
"""
from __future__ import annotations

import http.client
import json
import os
import re
import socket
import subprocess
import sys
import threading
import time
import urllib.error
import urllib.request
from collections import deque

CREATE_NO_WINDOW = 0x08000000 if os.name == "nt" else 0
DETACHED_PROCESS = 0x00000008
CREATE_NEW_PROCESS_GROUP = 0x00000200

_OUT_LOCK = threading.Lock()
_LOG_LOCK = threading.Lock()


def emit(payload: dict) -> None:
    """stdout 只写协议 JSON 行，写后立即 flush。"""
    with _OUT_LOCK:
        sys.stdout.write(json.dumps(payload, ensure_ascii=False) + "\n")
        sys.stdout.flush()


def log(message: str) -> None:
    """诊断日志走 stderr，绝不污染 stdout。"""
    with _LOG_LOCK:
        try:
            sys.stderr.write(message.rstrip() + "\n")
            sys.stderr.flush()
        except Exception:
            pass


def _base_dir() -> str:
    if getattr(sys, "frozen", False):
        return os.path.dirname(os.path.abspath(sys.executable))
    return os.path.dirname(os.path.abspath(__file__))


def _app_data_dir() -> str:
    appdata = os.environ.get("APPDATA")
    if not appdata:
        appdata = os.path.join(os.path.expanduser("~"), "AppData", "Roaming")
    return os.path.join(appdata, "feiyang", "Feiyang Pet")


def _host_arch() -> str:
    machine = (os.environ.get("PROCESSOR_ARCHITECTURE") or os.environ.get("PROCESSOR_ARCHITEW6432") or "").upper()
    if machine in ("ARM64", "AARCH64"):
        return "arm64"
    if machine:
        return "x64"
    import platform

    return "arm64" if platform.machine().lower() in ("arm64", "aarch64") else "x64"


def _emit_usage_logs(stream, prefix: str, tail: deque) -> None:
    try:
        for line in iter(stream.readline, ""):
            line = line.rstrip()
            if not line:
                continue
            tail.append(line)
            log(f"[{prefix}] {line}")
    except Exception:
        pass
    finally:
        try:
            stream.close()
        except Exception:
            pass


def _free_port() -> int:
    s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    try:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]
    finally:
        s.close()


_VULKAN_RE = re.compile(r"^\s*(Vulkan\d+):\s*(.+?)\s*\(([^()]*)\)\s*$")


def _probe_vulkan(exe: str) -> tuple[str, str] | None:
    try:
        result = subprocess.run(
            [exe, "--list-devices"],
            cwd=os.path.dirname(exe),
            capture_output=True,
            timeout=25,
            creationflags=CREATE_NO_WINDOW,
        )
    except Exception as exc:
        log(f"Vulkan probe failed: {exc}")
        return None
    output = (result.stdout or b"").decode("utf-8", "replace") + "\n" + (result.stderr or b"").decode("utf-8", "replace")
    log(output)
    devices = []
    for line in output.splitlines():
        m = _VULKAN_RE.match(line)
        if m:
            devices.append((m.group(1), f"{m.group(2).strip()} ({m.group(3).strip()})"))
    if result.returncode != 0 or not devices:
        return None
    forced = (os.environ.get("FEIYANG_CHAT_VULKAN_DEVICE") or "").strip()
    if forced:
        for dev_id, label in devices:
            if dev_id == forced:
                return dev_id, label
    return devices[0]


def _installed_chat_packs() -> list[dict]:
    """发现本机已安装的聊天模型 DLC（与独立聊天窗口共享目录）。"""
    packs = []
    roots = [
        os.path.join(_base_dir(), "models"),  # 插件自带 models/（可选）
    ]
    # 本地插件目录自带 models/ + runtime/：按作者协议“用户自备模型/运行时”布局支持。
    local_models = []
    if os.path.isdir(roots[0]):
        for name in sorted(os.listdir(roots[0])):
            if name.lower().endswith(".gguf") and "mmproj" not in name.lower():
                local_models.append((name, os.path.join(roots[0], name)))
    if local_models:
        model_name, model_path = local_models[0]
        mmproj = None
        for name in sorted(os.listdir(roots[0])):
            if name.lower().endswith(".gguf") and "mmproj" in name.lower():
                mmproj = os.path.join(roots[0], name)
                break
        runtime_root = os.path.join(_base_dir(), "runtime")
        runtimes = []
        if os.path.isdir(runtime_root):
            for dirpath, _dirnames, filenames in os.walk(runtime_root):
                if "llama-server.exe" in filenames:
                    rel = os.path.relpath(os.path.join(dirpath, "llama-server.exe"), _base_dir()).replace("\\", "/")
                    low = rel.lower()
                    backend = "vulkan" if "vulkan" in low else "cpu"
                    runtimes.append({"backend": backend, "serverExe": rel, "arch": _host_arch(), "label": "Vulkan" if backend == "vulkan" else "CPU"})
        runtimes.sort(key=lambda r: (r["backend"] != "vulkan", r["serverExe"]))
        packs.append({
            "id": "local",
            "name": os.path.splitext(model_name)[0],
            "modelId": os.path.splitext(model_name)[0],
            "dir": _base_dir(),
            "modelFile": os.path.relpath(model_path, _base_dir()).replace("\\", "/"),
            "mmprojFile": os.path.relpath(mmproj, _base_dir()).replace("\\", "/") if mmproj else None,
            "contextLength": 4096,
            "runtimes": runtimes,
        })

    dlc_root = os.path.join(_app_data_dir(), "dlc")
    if os.path.isdir(dlc_root):
        for name in sorted(os.listdir(dlc_root)):
            if not name.startswith("chat-"):
                continue
            pack_dir = os.path.join(dlc_root, name)
            installed = os.path.join(pack_dir, "_installed.json")
            if not os.path.isfile(installed):
                continue
            try:
                data = json.loads(open(installed, "r", encoding="utf-8-sig").read())
                pack = data.get("pack") or {}
                chat = pack.get("chat") or {}
                model_file = chat.get("modelFile")
                if not model_file:
                    continue
                packs.append({
                    "id": pack.get("id") or name,
                    "name": pack.get("name") or name,
                    "modelId": chat.get("modelId") or name,
                    "dir": pack_dir,
                    "modelFile": model_file,
                    "mmprojFile": chat.get("mmprojFile"),
                    "contextLength": int(chat.get("contextLength") or 4096),
                    "runtimes": chat.get("runtimes") or [],
                })
            except Exception as exc:
                log(f"skip installed chat pack {name}: {exc}")
    return packs


class LlamaService:
    def __init__(self) -> None:
        self.process: subprocess.Popen | None = None
        self.port: int = 0
        self.pack: dict | None = None
        self.runtime_label: str = ""
        self._logs: deque = deque(maxlen=80)
        self._log_threads: list[threading.Thread] = []

    def _spawn_runtime(self, exe_abs: str, model_abs: str, mmproj_abs: str | None, pack: dict, backend: str) -> str:
        port = _free_port()
        exe_dir = os.path.dirname(exe_abs)
        args = [
            exe_abs,
            "-m", model_abs,
        ]
        if mmproj_abs:
            args += ["--mmproj", mmproj_abs]
        args += [
            "-c", str(pack.get("contextLength") or 4096),
            "-t", "6",
            "--host", "127.0.0.1",
            "--port", str(port),
            "--alias", str(pack.get("modelId") or "assistant"),
            "--jinja",
            "-np", "1",
        ]
        self._logs.clear()
        label = ""
        if backend == "vulkan":
            device = _probe_vulkan(exe_abs)
            if device is None:
                raise RuntimeError("Vulkan 设备探测失败")
            dev_id, dev_label = device
            args += [
                "-ngl", "99",
                "-fa", "auto",
                "--device", dev_id,
                "--split-mode", "none",
                "--main-gpu", "0",
            ]
            label = f"Vulkan · {dev_label}"
        else:
            label = f"CPU · {_host_arch()}"
        log("start " + " ".join(args))
        proc = subprocess.Popen(
            args,
            cwd=exe_dir,
            stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            encoding="utf-8",
            errors="replace",
            creationflags=CREATE_NO_WINDOW,
        )
        tail_prefix = "llama-server"
        for stream in (proc.stdout, proc.stderr):
            if stream is not None:
                t = threading.Thread(target=_emit_usage_logs, args=(stream, tail_prefix, self._logs), daemon=True)
                t.start()
                self._log_threads.append(t)
        deadline = time.monotonic() + (180 if backend == "vulkan" else 360)
        try:
            while time.monotonic() < deadline:
                if proc.poll() is not None:
                    raise RuntimeError(f"llama-server 提前退出(code={proc.returncode})")
                try:
                    with urllib.request.urlopen(f"http://127.0.0.1:{port}/health", timeout=2) as response:
                        if response.status == 200:
                            self.process = proc
                            self.port = port
                            self.runtime_label = label
                            return label
                except Exception:
                    pass
                time.sleep(0.35)
            raise RuntimeError("加载超时")
        except Exception:
            try:
                proc.terminate()
                proc.wait(timeout=3)
            except Exception:
                try:
                    proc.kill()
                except Exception:
                    pass
            raise

    def start(self) -> dict:
        packs = _installed_chat_packs()
        if not packs:
            raise RuntimeError(
                "未找到本地聊天模型。请先打开「飞扬娘本地聊天」独立窗口下载模型，"
                "或把 GGUF 放入插件目录的 models\\ 并在 runtime\\ 放入 llama-server.exe。"
            )
        wanted = (os.environ.get("FEIYANG_CHAT_MODEL") or "").strip()
        selected = None
        if wanted:
            for pack in packs:
                if wanted in (pack["id"], pack["modelId"], pack["name"]):
                    selected = pack
                    break
            if selected is None:
                raise RuntimeError(f"找不到指定模型「{wanted}」。可用模型：" + "、".join(f'{p["id"]}（{p["name"]}）' for p in packs))
        else:
            selected = next((p for p in packs if p["id"] == "chat-gemma3-1b"), packs[0])
        current_arch = _host_arch()
        runtimes = []
        for runtime in selected.get("runtimes") or []:
            arch = str(runtime.get("arch") or "x64")
            backend = str(runtime.get("backend") or ("vulkan" if "vulkan" in str(runtime.get("id", "")).lower() else "cpu"))
            if arch != current_arch:
                continue
            runtimes.append({
                "backend": backend,
                "serverExe": runtime.get("serverExe") or runtime.get("id") + "/llama-server.exe",
                "label": runtime.get("label") or runtime.get("id"),
            })
            if runtime.get("serverExe") is None and runtime.get("id"):
                runtimes[-1]["serverExe"] = f'{runtime.get("id")}/llama-server.exe'
        # 无 runtimes 清单时支持 runtime/x64-cpu、runtime/x64-vulkan 约定。
        if not runtimes:
            for rid, backend in ((f"{current_arch}-vulkan", "vulkan"), (f"{current_arch}-cpu", "cpu")):
                candidate = os.path.join(selected["dir"], "runtime", rid, "llama-server.exe")
                if os.path.isfile(candidate):
                    runtimes.append({"backend": backend, "serverExe": f"runtime/{rid}/llama-server.exe", "label": rid})
        prefer = (os.environ.get("FEIYANG_CHAT_ACCEL") or "auto").strip().lower()
        if prefer in ("cpu", "off", "0") or os.environ.get("FEIYANG_CHAT_VULKAN") == "0":
            runtimes = [r for r in runtimes if r["backend"] != "vulkan"]
        runtimes.sort(key=lambda r: (r["backend"] != "vulkan", r["serverExe"]))
        if not runtimes:
            raise RuntimeError(f"找不到适配 {current_arch} 的推理运行时。请确认模型 DLC 完整，或重新下载安装。")
        model_abs = os.path.join(selected["dir"], str(selected["modelFile"]).replace("/", os.sep))
        if not os.path.isfile(model_abs):
            raise RuntimeError(f"缺少模型文件：{model_abs}。请重新下载安装聊天模型。")
        mmproj_file = selected.get("mmprojFile")
        mmproj_abs = os.path.join(selected["dir"], str(mmproj_file).replace("/", os.sep)) if mmproj_file else None
        if mmproj_abs and not os.path.isfile(mmproj_abs):
            raise RuntimeError(f"缺少多模态投影器：{mmproj_abs}。请重新下载安装聊天模型。")
        errors = []
        for runtime in runtimes:
            exe_abs = os.path.join(selected["dir"], str(runtime["serverExe"]).replace("/", os.sep))
            if not os.path.isfile(exe_abs):
                errors.append(f'{runtime["label"]}: 缺少 {exe_abs}')
                continue
            try:
                self._spawn_runtime(exe_abs, model_abs, mmproj_abs, selected, runtime["backend"])
                self.pack = selected
                log(f"ready: {selected['id']} / {self.runtime_label}")
                return selected
            except Exception as exc:
                errors.append(f'{runtime.get("label", runtime["backend"])}: {exc}')
                log(f"runtime failed: {errors[-1]}")
        raise RuntimeError("模型加载失败：" + "；".join(errors) + "。可尝试关闭 Vulkan 或重新下载模型。")

    def stop(self) -> None:
        proc = self.process
        self.process = None
        if proc is None:
            return
        try:
            proc.terminate()
            proc.wait(timeout=2.5)
        except Exception:
            try:
                proc.kill()
            except Exception:
                pass
            try:
                proc.wait(timeout=2)
            except Exception:
                pass


class ChatBridge:
    def __init__(self) -> None:
        self.llama = LlamaService()
        self.cancels: dict[str, threading.Event] = {}
        self.connections: dict[str, http.client.HTTPConnection] = {}
        self._lock = threading.Lock()
        self._workers: list[threading.Thread] = []

    def _close_connection(self, req_id: str) -> None:
        with self._lock:
            conn = self.connections.get(req_id)
        if conn is None:
            return
        try:
            if conn.sock is not None:
                conn.sock.shutdown(socket.SHUT_RDWR)
        except Exception:
            pass
        try:
            conn.close()
        except Exception:
            pass

    def _chat_body(self, messages: list, params: dict) -> dict:
        model_id = str((self.llama.pack or {}).get("modelId") or "gemma3-1b")
        max_tokens = params.get("max_tokens", params.get("maxTokens", 512))
        try:
            max_tokens = int(max_tokens)
        except Exception:
            max_tokens = 512
        temperature = params.get("temperature", 0.7)
        try:
            temperature = float(temperature)
        except Exception:
            temperature = 0.7
        body: dict = {
            "model": model_id,
            "messages": messages,
            "max_tokens": max(1, min(max_tokens, 8192)),
            "temperature": temperature,
            "stream": True,
            "stream_options": {"include_usage": True},
        }
        if model_id.startswith("gemma4"):
            body["chat_template_kwargs"] = {"enable_thinking": False}
        return body

    def _run_chat(self, req_id: str, messages: list, params: dict) -> None:
        cancel = threading.Event()
        with self._lock:
            self.cancels[req_id] = cancel
        conn = None
        terminal_sent = False
        usage: dict = {}

        def send_terminal(payload: dict) -> None:
            nonlocal terminal_sent
            if not terminal_sent:
                terminal_sent = True
                emit(payload)

        try:
            if not isinstance(messages, list) or not messages:
                send_terminal({"event": "error", "id": req_id, "message": "请求缺少 messages 对话内容。"})
                return
            if self.llama.process is None or self.llama.process.poll() is not None:
                raise RuntimeError("本地模型进程未运行。")
            conn = http.client.HTTPConnection("127.0.0.1", self.llama.port, timeout=180)
            with self._lock:
                self.connections[req_id] = conn
            body = json.dumps(self._chat_body(messages, params or {}), ensure_ascii=False).encode("utf-8")
            conn.request("POST", "/v1/chat/completions", body=body, headers={
                "Content-Type": "application/json",
                "Accept": "text/event-stream",
            })
            response = conn.getresponse()
            if response.status != 200:
                raw = response.read().decode("utf-8", "replace")
                message = ""
                try:
                    parsed = json.loads(raw)
                    if isinstance(parsed.get("error"), dict):
                        message = str(parsed["error"].get("message") or "")
                except Exception:
                    pass
                send_terminal({"event": "error", "id": req_id, "message": "模型推理失败：" + (message.strip() or f"HTTP {response.status}")})
                return
            while True:
                if cancel.is_set():
                    break
                try:
                    raw_line = response.readline()
                except Exception as exc:
                    if cancel.is_set():
                        break
                    raise RuntimeError(f"读取模型流失败：{exc}")
                if not raw_line:
                    break
                line = raw_line.decode("utf-8", "replace").strip()
                if not line.startswith("data:"):
                    continue
                payload_text = line[5:].strip()
                if not payload_text:
                    continue
                if payload_text == "[DONE]":
                    break
                try:
                    event = json.loads(payload_text)
                except Exception:
                    continue
                if isinstance(event.get("error"), dict):
                    raise RuntimeError(str(event["error"].get("message") or "模型返回错误"))
                u = event.get("usage")
                if isinstance(u, dict):
                    if u.get("prompt_tokens") is not None:
                        usage["promptTokens"] = int(u["prompt_tokens"])
                    if u.get("completion_tokens") is not None:
                        usage["completionTokens"] = int(u["completion_tokens"])
                choices = event.get("choices")
                if not isinstance(choices, list) or not choices or not isinstance(choices[0], dict):
                    continue
                delta = choices[0].get("delta")
                if not isinstance(delta, dict):
                    continue
                content = delta.get("content")
                text = ""
                if isinstance(content, str):
                    text = content
                elif isinstance(content, list):
                    parts = []
                    for item in content:
                        if isinstance(item, dict) and item.get("type") == "text" and isinstance(item.get("text"), str):
                            parts.append(item["text"])
                    text = "".join(parts)
                if text and not cancel.is_set():
                    emit({"event": "delta", "id": req_id, "text": text})
            if cancel.is_set():
                send_terminal({"event": "chat_done", "id": req_id, "cancelled": True})
            else:
                done = {"event": "chat_done", "id": req_id}
                if usage:
                    done["usage"] = usage
                send_terminal(done)
        except Exception as exc:
            if cancel.is_set():
                send_terminal({"event": "chat_done", "id": req_id, "cancelled": True})
            else:
                send_terminal({"event": "error", "id": req_id, "message": f"生成失败：{exc}"})
                proc = self.llama.process
                if proc is not None and proc.poll() is not None:
                    emit({"event": "fatal", "message": "本地模型进程已退出。请重新启动对话插件。"})
        finally:
            with self._lock:
                self.cancels.pop(req_id, None)
                self.connections.pop(req_id, None)
            try:
                if conn is not None:
                    conn.close()
            except Exception:
                pass

    def cancel(self, req_id: str) -> None:
        with self._lock:
            event = self.cancels.get(req_id)
        if event is not None:
            event.set()
        self._close_connection(req_id)

    def chat(self, req_id: str, messages: list, params: dict) -> None:
        worker = threading.Thread(target=self._run_chat, args=(req_id, messages, params or {}), daemon=True)
        with self._lock:
            self._workers = [w for w in self._workers if w.is_alive()]
            self._workers.append(worker)
        worker.start()

    def shutdown(self) -> None:
        with self._lock:
            ids = list(self.cancels.keys())
        for req_id in ids:
            self.cancel(req_id)
        self.llama.stop()
        for worker in list(self._workers):
            worker.join(timeout=1.0)


def run_action(argv: list[str]) -> int:
    base = _base_dir()
    app_dir = os.path.join(base, "app")
    exe = os.path.join(app_dir, "feiyang_pet.exe")
    try:
        if not os.path.isfile(exe):
            emit({"event": "result", "status": "error", "summary": {"launched": False}, "outputs": [], "message": f"聊天应用不存在: {exe}"})
            return 1
        creationflags = DETACHED_PROCESS | CREATE_NEW_PROCESS_GROUP if os.name == "nt" else 0
        subprocess.Popen(
            [exe],
            cwd=app_dir,
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            close_fds=True,
            creationflags=creationflags,
        )
        emit({"event": "result", "status": "ok", "summary": {"launched": True}, "outputs": []})
        return 0
    except Exception as exc:
        emit({"event": "result", "status": "error", "summary": {"launched": False}, "outputs": [], "message": str(exc)})
        return 1


def run_service() -> int:
    bridge = ChatBridge()
    try:
        pack = bridge.llama.start()
    except Exception as exc:
        emit({"event": "fatal", "message": str(exc)})
        return 1
    emit({
        "event": "ready",
        "model": str(pack.get("name") or pack.get("id") or ""),
        "info": {
            "backend": "feiyang_chat / llama.cpp",
            "model": str(pack.get("modelId") or ""),
            "runtime": bridge.llama.runtime_label,
            "supportsVision": bool(pack.get("mmprojFile")),
        },
    })
    try:
        for raw_line in sys.stdin:
            line = raw_line.strip()
            if not line:
                continue
            try:
                event = json.loads(line)
            except Exception:
                continue
            if not isinstance(event, dict):
                continue
            kind = event.get("event")
            req_id = str(event.get("id", ""))
            if kind == "chat":
                bridge.chat(req_id, event.get("messages") or [], event.get("params") or {})
            elif kind == "cancel":
                bridge.cancel(req_id)
            # 不认识的 event 按契约忽略
    except KeyboardInterrupt:
        pass
    finally:
        bridge.shutdown()
    return 0


def main(argv: list[str]) -> int:
    for stream in (sys.stdin, sys.stdout, sys.stderr):
        if stream is not None and hasattr(stream, "reconfigure"):
            try:
                stream.reconfigure(encoding="utf-8")
            except Exception:
                pass
    if any(a == "--request" or a.startswith("--request=") for a in argv[1:]):
        return run_action(argv)
    return run_service()


if __name__ == "__main__":
    sys.exit(main(sys.argv))
