"""Temporarily route Chrome and Spotify without changing the Windows default."""
import json
import msvcrt
import os
from pathlib import Path

import psutil
import winappaudiorouter as router
from winappaudiorouter.com import com_initialized
from winappaudiorouter.device_ids import pack_render_device_id
from winappaudiorouter.policy_config import PolicyConfigFactory


APPS = {"chrome.exe": "Chrome", "spotify.exe": "Spotify"}
RENDER = 0
PLAYBACK_ROLES = (0, 1)  # Console and multimedia


class AudioRouting:
    def __init__(self):
        directory = Path(os.environ["LOCALAPPDATA"]) / "TrackSeparator"
        directory.mkdir(exist_ok=True)
        self.journal = directory / "audio-routing.json"
        self.lock = (directory / "audio-routing.lock").open("a+b")
        try:
            self.lock.seek(0)
            msvcrt.locking(self.lock.fileno(), msvcrt.LK_NBLCK, 1)
        except OSError:
            self.lock.close()
            raise RuntimeError("Otra instancia ya controla las salidas de audio.") from None
        try:
            self.saved = json.loads(self.journal.read_text()) if self.journal.exists() else {}
        except Exception:
            self.lock.close()
            raise
        self.routed = set()

    def save(self):
        temporary = self.journal.with_suffix(".tmp")
        temporary.write_text(json.dumps(self.saved))
        temporary.replace(self.journal)

    def restore(self, processes):
        with com_initialized(), PolicyConfigFactory() as policy:
            for name, record in list(self.saved.items()):
                pids = processes.get(name)
                if not pids:
                    continue
                pid = pids[0]
                for role, previous in zip(PLAYBACK_ROLES, record["previous"]):
                    current = policy.get_persisted_default_endpoint(pid, RENDER, role)
                    if current == record["target"]:
                        policy.set_persisted_default_endpoint(pid, RENDER, role, previous)
                del self.saved[name]
                self.routed.discard(name)
                self.save()
        return [APPS[name] for name in self.saved]

    @staticmethod
    def processes():
        processes = {}
        for process in psutil.process_iter(["name"]):
            name = (process.info["name"] or "").lower()
            if name in APPS:
                processes.setdefault(name, []).append(process.pid)
        return processes

    def update(self):
        processes = self.processes()
        sessions = {}
        for session in router.list_app_sessions():
            name = (session.process_name or "").lower()
            if name in APPS:
                sessions.setdefault(name, []).append(session.process_id)
        self.restore({name: sessions.get(name, pids) for name, pids in processes.items()
                      if name not in self.routed})

        pending = sessions.keys() - self.saved.keys()
        if pending:
            cable = next((device for device in router.list_output_devices()
                          if device.name.startswith("CABLE Input (VB-Audio")), None)
            if cable is None:
                raise RuntimeError("Windows no encontró CABLE Input.")
            target = pack_render_device_id(cable.id)
            with com_initialized(), PolicyConfigFactory() as policy:
                for name in pending:
                    pid = sessions[name][0]
                    previous = [policy.get_persisted_default_endpoint(pid, RENDER, role)
                                for role in PLAYBACK_ROLES]
                    # Migrate manual routing from earlier betas to the Windows default.
                    previous = [None if device == target else device for device in previous]
                    self.saved[name] = {"previous": previous, "target": target}
                    self.save()
                    for role in PLAYBACK_ROLES:
                        if policy.get_persisted_default_endpoint(pid, RENDER, role) != target:
                            policy.set_persisted_default_endpoint(pid, RENDER, role, target)
                    self.routed.add(name)
        return ", ".join(APPS[name] for name in APPS if name in self.routed)

    def close(self):
        try:
            processes = self.processes()
            for session in router.list_app_sessions():
                name = (session.process_name or "").lower()
                if name in APPS:
                    processes.setdefault(name, []).insert(0, session.process_id)
            return self.restore(processes)
        finally:
            self.lock.close()
