"""Cliente iOS / Xcode Simulator (xcrun simctl, parcheo automatico de .ipa para Apple Silicon y puente AXAudit)."""

import glob
import json
import os
import plistlib
import re
import shutil
import subprocess
import tempfile
import time
from .config import SCRIPT_DIR


_PATCHED_IPA_CACHE = {}


class IosClient:
    """Encapsula todas las operaciones sobre xcrun simctl, instalacion de .ipa/.app y vo_bridge."""

    def __init__(self, device="booted", timeout=30):
        self.device = device or "booted"
        self.timeout = timeout
        self.device_name = ""
        self.os_version = ""
        self.is_physical = False
        self.devicectl_id = ""
        self._rec_proc = None
        self._rec_path = None

    def _simctl(self, args, check=False, timeout=None, raw=False):
        cmd = ["xcrun", "simctl"] + list(args)
        r = subprocess.run(
            cmd,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            check=check,
            timeout=timeout or self.timeout,
        )
        return r.stdout if raw else r.stdout.decode("utf-8", "replace")

    def _devicectl_json(self, sub_args, timeout=20):
        with tempfile.NamedTemporaryFile("w+", suffix=".json", delete=False) as tf:
            jpath = tf.name
        try:
            subprocess.run(
                ["xcrun", "devicectl"] + list(sub_args) + ["--json-output", jpath],
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                check=False,
                timeout=timeout,
            )
            if os.path.isfile(jpath) and os.path.getsize(jpath) > 2:
                with open(jpath, "r", encoding="utf-8") as fp:
                    return json.load(fp)
        except Exception:
            pass
        finally:
            try:
                os.remove(jpath)
            except OSError:
                pass
        return {}

    def list_physical_devices(self):
        """Lista todos los iPhones/iPads fisicos emparejados o conectados por USB/Wi-Fi via `xcrun devicectl`."""
        data = self._devicectl_json(["list", "devices"], timeout=15)
        devs = (data.get("result") or {}).get("devices") or []
        out = []
        for d in devs:
            hw = d.get("hardwareProperties") or {}
            if hw.get("reality") == "simulated":
                continue
            dp = d.get("deviceProperties") or {}
            cp = d.get("connectionProperties") or {}
            udid = hw.get("udid") or d.get("identifier") or ""
            tunnel = cp.get("tunnelState") or "unavailable"
            pairing = cp.get("pairingState") or ""
            transport = cp.get("transportType") or ""
            connected = tunnel in ("connected", "available", "connecting") or transport in ("wired", "localNetwork") or pairing == "paired" and tunnel != "unavailable"
            out.append({
                "name": dp.get("name") or hw.get("marketingName") or "iPhone",
                "udid": udid,
                "devicectl_id": d.get("identifier") or udid,
                "model": hw.get("marketingName") or hw.get("productType") or "iPhone",
                "ios_version": dp.get("osVersionNumber") or "?",
                "state": "Connected" if connected else "Unavailable",
                "transport": transport or ("USB/Wi-Fi" if connected else "offline"),
                "is_physical": True,
            })
        out.sort(key=lambda x: (x["state"] == "Connected", x["ios_version"], x["name"]), reverse=True)
        return out

    def list_simulators(self):
        """Devuelve la lista de simuladores iOS disponibles con nombre, udid, estado y version de iOS."""
        raw = self._simctl(["list", "devices", "available", "-j"])
        data = json.loads(raw or "{}")
        out = []
        for runtime_id, devs in (data.get("devices") or {}).items():
            if "iOS" not in runtime_id:
                continue
            m_ver = re.search(r"iOS-(\d+-\d+)", runtime_id)
            ios_ver = m_ver.group(1).replace("-", ".") if m_ver else runtime_id.split(".")[-1]
            for d in devs:
                if not d.get("isAvailable", True):
                    continue
                out.append({
                    "name": d.get("name", ""),
                    "udid": d.get("udid", ""),
                    "state": d.get("state", "Shutdown"),
                    "ios_version": ios_ver,
                })
        out.sort(key=lambda x: (x["state"] == "Booted", x["ios_version"], x["name"]), reverse=True)
        return out

    def ensure_simulator_running(self, sim_name_or_udid=None, boot_timeout=90, require_physical=False):
        """Resuelve el dispositivo iOS objetivo:
        - Si `require_physical=True` (--real-device) o el target coincide con un iPhone fisico conectado:
          selecciona el iPhone fisico por USB/Wi-Fi sin invocar simctl boot.
        - En modo simulador: asegura que el simulador objetivo este encendido (Booted)."""
        target = (sim_name_or_udid or self.device or "booted").strip()
        phys_devs = self.list_physical_devices()
        conn_phys = [p for p in phys_devs if p["state"] == "Connected"]

        matched_phys = None
        if target.lower() not in ("booted", ""):
            t_low = target.lower().replace("-", "")
            for p in phys_devs:
                if (
                    p["udid"].lower().replace("-", "") == t_low
                    or p["devicectl_id"].lower().replace("-", "") == t_low
                    or p["name"].lower() == target.lower()
                ):
                    matched_phys = p
                    break

        if require_physical or matched_phys:
            chosen_p = matched_phys or (conn_phys[0] if conn_phys else None)
            if not chosen_p:
                if phys_devs:
                    names = ", ".join("%s (%s)" % (p["name"], p["udid"]) for p in phys_devs)
                    raise RuntimeError(
                        "iPhone fisico emparejado (%s) pero desconectado -> conectalo por cable USB, desbloquealo y pulsa 'Confiar en este ordenador'."
                        % names
                    )
                raise RuntimeError(
                    "No se detecto ningun iPhone fisico en Xcode (xcrun devicectl list devices). Conectalo por USB y habilita Modo Desarrollador."
                )
            if chosen_p["state"] != "Connected":
                raise RuntimeError(
                    "El iPhone fisico '%s' (%s) figura como desconectado -> conectalo por cable USB y desbloquea la pantalla."
                    % (chosen_p["name"], chosen_p["udid"])
                )
            self.device = chosen_p["udid"]
            self.devicectl_id = chosen_p["devicectl_id"]
            self.device_name = "%s (%s)" % (chosen_p["name"], chosen_p["model"])
            self.os_version = chosen_p["ios_version"]
            self.is_physical = True
            return self.device

        self.is_physical = False
        sims = self.list_simulators()
        if not sims:
            raise RuntimeError("No se encontraron simuladores iOS disponibles en Xcode (xcrun simctl list).")

        chosen = None
        if target.lower() == "booted":
            booted = [s for s in sims if s["state"] == "Booted"]
            if booted:
                chosen = booted[0]
            else:
                iphones = [s for s in sims if "iPhone" in s["name"]]
                chosen = iphones[0] if iphones else sims[0]
        else:
            t_norm = target.lower().replace("xr", "xʀ")
            for s in sims:
                if s["udid"].lower() == target.lower():
                    chosen = s
                    break
            if not chosen:
                exact_matches = [
                    s for s in sims
                    if s["name"].lower() == target.lower() or s["name"].lower() == t_norm
                ]
                matches = exact_matches or [
                    s for s in sims
                    if target.lower() in s["name"].lower() or t_norm in s["name"].lower()
                ]
                if matches:
                    booted_m = [s for s in matches if s["state"] == "Booted"]
                    chosen = booted_m[0] if booted_m else matches[0]

        if not chosen:
            raise RuntimeError("No se encontró ningún simulador iOS que coincida con '%s'." % target)

        self.device = chosen["udid"]
        self.device_name = chosen["name"]
        self.os_version = chosen["ios_version"]

        if chosen["state"] != "Booted":
            print("      [simulador] iniciando '%s' (iOS %s, %s)..." % (chosen["name"], chosen["ios_version"], chosen["udid"]))
            self._simctl(["boot", self.device], check=False, timeout=boot_timeout)
            self._simctl(["bootstatus", self.device, "-b"], check=False, timeout=boot_timeout)
            time.sleep(2.5)
        return self.device

    def preflight_check(self):
        """Devuelve metadatos del dispositivo iOS activo (UDID, modelo, version de iOS, locale)."""
        if not self.device_name or self.device == "booted":
            self.ensure_simulator_running()
        if self.is_physical:
            return {
                "device": self.device,
                "name": "%s [Physical iPhone]" % (self.device_name or "iPhone"),
                "sdk": "iOS %s" % (self.os_version or "?"),
                "locale": "device-native",
                "is_physical": True,
            }
        loc = self._simctl(["spawn", self.device, "defaults", "read", "Apple Global Domain", "AppleLocale"]).strip()
        if not loc or "does not exist" in loc:
            loc = "es_AR"
        sim_label = self.device_name or "iPhone Simulator"
        if "simulator" not in sim_label.lower():
            sim_label = "%s (Xcode Simulator)" % sim_label
        return {
            "device": self.device,
            "name": sim_label,
            "sdk": "iOS %s" % (self.os_version or "?"),
            "locale": loc.replace("_", "-"),
            "is_physical": False,
        }

    def ensure_locale(self, target_locale):
        """Configura el idioma y region preferidos en el simulador iOS (ej. 'es-AR' o 'en-US').
        En un iPhone fisico no altera la configuracion global del telefono."""
        if not target_locale or self.is_physical:
            return None
        lang = target_locale.replace("_", "-")
        apple_loc = target_locale.replace("-", "_")
        self._simctl(["spawn", self.device, "defaults", "write", "Apple Global Domain", "AppleLanguages", "-array", lang])
        self._simctl(["spawn", self.device, "defaults", "write", "Apple Global Domain", "AppleLocale", "-string", apple_loc])
        return lang

    @staticmethod
    def _mobiledevice_session(udid="", action_fn=None):
        """Conecta por USB a un iPhone fisico via MobileDevice.framework (funciona incluso sin Modo Desarrollador / DDI)."""
        import ctypes
        from ctypes import CFUNCTYPE, POINTER, Structure, c_bool, c_char_p, c_double, c_int, c_long, c_uint32, c_void_p

        md = ctypes.CDLL("/System/Library/PrivateFrameworks/MobileDevice.framework/MobileDevice")
        cf = ctypes.CDLL("/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation")
        cf.CFRunLoopRunInMode.argtypes = [c_void_p, c_double, c_bool]
        kCFRunLoopDefaultMode = c_void_p.in_dll(cf, "kCFRunLoopDefaultMode")
        cf.CFStringCreateWithCString.restype = c_void_p
        cf.CFStringCreateWithCString.argtypes = [c_void_p, c_char_p, c_uint32]
        cf.CFStringGetCString.restype = c_bool
        cf.CFStringGetCString.argtypes = [c_void_p, c_char_p, c_long, c_uint32]

        def cfstr(s):
            return cf.CFStringCreateWithCString(None, s.encode("utf-8"), 0x08000100)

        def from_cfstr(ref):
            if not ref:
                return ""
            buf = ctypes.create_string_buffer(512)
            return buf.value.decode("utf-8", "replace") if cf.CFStringGetCString(ref, buf, 512, 0x08000100) else ""

        class AMDeviceNotificationCallbackInfo(Structure):
            _fields_ = [("dev", c_void_p), ("msg", c_uint32), ("subscription", c_void_p)]

        devs = []
        CB = CFUNCTYPE(None, POINTER(AMDeviceNotificationCallbackInfo), c_void_p)
        cb = CB(lambda p, _: devs.append(p.contents.dev) if p.contents.msg == 1 else None)
        notif = c_void_p()
        md.AMDeviceNotificationSubscribe(cb, 0, 0, None, ctypes.byref(notif))
        cf.CFRunLoopRunInMode(kCFRunLoopDefaultMode, 1.0, False)
        if not devs:
            return None

        md.AMDeviceCopyDeviceIdentifier.restype = c_void_p
        md.AMDeviceCopyDeviceIdentifier.argtypes = [c_void_p]
        md.AMDeviceConnect.argtypes = [c_void_p]
        md.AMDeviceValidatePairing.argtypes = [c_void_p]
        md.AMDeviceStartSession.argtypes = [c_void_p]
        md.AMDeviceStopSession.argtypes = [c_void_p]
        md.AMDeviceDisconnect.argtypes = [c_void_p]

        u_norm = (udid or "").lower().replace("-", "")
        target_dev = devs[0]
        for d in devs:
            did = from_cfstr(md.AMDeviceCopyDeviceIdentifier(d)).lower().replace("-", "")
            if u_norm and did == u_norm:
                target_dev = d
                break

        md.AMDeviceConnect(target_dev)
        md.AMDeviceValidatePairing(target_dev)
        md.AMDeviceStartSession(target_dev)
        try:
            return action_fn(md, cf, target_dev, cfstr, from_cfstr) if action_fn else True
        finally:
            md.AMDeviceStopSession(target_dev)
            md.AMDeviceDisconnect(target_dev)

    def list_installed_apps(self):
        """Lista los bundleIdentifiers de las aplicaciones de usuario instaladas en el dispositivo o simulador."""
        if self.is_physical:
            data = self._devicectl_json(["device", "info", "apps", "--device", self.devicectl_id or self.device], timeout=20)
            apps = ((data.get("result") or {}).get("apps") or [])
            if apps:
                return sorted(set(
                    a.get("bundleIdentifier", "")
                    for a in apps
                    if a.get("bundleIdentifier") and not a.get("bundleIdentifier", "").startswith("com.apple.")
                ))
            import ctypes
            from ctypes import POINTER, c_long, c_void_p

            def _lookup(md, cf, dev, _cfstr, from_cfstr):
                md.AMDeviceLookupApplications.argtypes = [c_void_p, c_void_p, POINTER(c_void_p)]
                cf.CFDictionaryGetCount.argtypes = [c_void_p]
                cf.CFDictionaryGetCount.restype = c_long
                cf.CFDictionaryGetKeysAndValues.argtypes = [c_void_p, POINTER(c_void_p), POINTER(c_void_p)]
                ad = c_void_p()
                if md.AMDeviceLookupApplications(dev, None, ctypes.byref(ad)) != 0 or not ad:
                    return []
                cnt = cf.CFDictionaryGetCount(ad)
                keys = (c_void_p * cnt)()
                vals = (c_void_p * cnt)()
                cf.CFDictionaryGetKeysAndValues(ad, keys, vals)
                return sorted(set(from_cfstr(keys[i]) for i in range(cnt) if not from_cfstr(keys[i]).startswith("com.apple.")))

            return self._mobiledevice_session(self.device, _lookup) or []
        out = self._simctl(["listapps", self.device])
        # Extraer CFBundleIdentifier de aplicaciones User
        bundles = []
        for m in re.finditer(r'"([a-zA-Z0-9_.-]+)"\s*=\s*\{(.*?)\n\s*\};', out, re.S):
            bid, body = m.group(1), m.group(2)
            if "com.apple." in bid:
                continue
            bundles.append(bid)
        return sorted(set(bundles))

    def get_foreground_package(self):
        """Detecta la app de usuario actualmente en ejecucion en el dispositivo o simulador."""
        apps = self.list_installed_apps()
        if self.is_physical:
            return (apps[0], "UIApplication") if apps else ("", "")
        ps_out = self._simctl(["spawn", self.device, "launchctl", "list"])
        for bid in apps:
            if bid in ps_out:
                return bid, "UIApplication"
        return (apps[0], "UIApplication") if apps else ("", "")

    @staticmethod
    def _extract_ipa_bundle_id(abs_path):
        if abs_path.endswith(".app") and os.path.isdir(abs_path):
            ip = os.path.join(abs_path, "Info.plist")
            if os.path.isfile(ip):
                with open(ip, "rb") as fp:
                    return plistlib.load(fp).get("CFBundleIdentifier", "")
            return ""
        tmp_dir = tempfile.mkdtemp(prefix="vo_ipa_id_")
        try:
            subprocess.run(["unzip", "-q", abs_path, "Payload/*.app/Info.plist", "-d", tmp_dir], check=False, timeout=45)
            plists = glob.glob(os.path.join(tmp_dir, "Payload", "*.app", "Info.plist"))
            if plists:
                with open(plists[0], "rb") as fp:
                    return plistlib.load(fp).get("CFBundleIdentifier", "")
        finally:
            shutil.rmtree(tmp_dir, ignore_errors=True)
        return ""

    def install_app_or_ipa(self, path):
        """Instala un paquete .app o .ipa:
        - En un iPhone fisico (--real-device): instala el .ipa/.app firmado directamente con `xcrun devicectl device install app`
          sin alterar su firma ni cabeceras Mach-O.
        - En Xcode Simulator: parchea automaticamente cabeceras Mach-O LC_BUILD_VERSION a IOSSIMULATOR con vtool y re-firma ad-hoc."""
        abs_path = os.path.abspath(os.path.expanduser(path))
        if not os.path.exists(abs_path):
            raise RuntimeError("No se encontró el archivo o paquete: %s" % abs_path)

        if self.is_physical:
            bid = self._extract_ipa_bundle_id(abs_path)
            target_id = self.devicectl_id or self.device
            print("      [ipa fisico] instalando %s en iPhone fisico (%s)..." % (os.path.basename(abs_path), self.device_name or target_id))
            subprocess.run(["xcrun", "devicectl", "manage", "pair", "--device", target_id], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False, timeout=20)
            r_dc = subprocess.run(
                ["xcrun", "devicectl", "device", "install", "app", "--device", target_id, abs_path],
                capture_output=True,
                text=True,
                check=False,
                timeout=240,
            )
            if r_dc.returncode != 0:
                import ctypes
                from ctypes import c_bool, c_char_p, c_int, c_long, c_uint32, c_void_p

                def _am_install(md, cf, dev, cfstr, _from_cfstr):
                    kKeyCb = c_void_p.in_dll(cf, "kCFTypeDictionaryKeyCallBacks")
                    kValCb = c_void_p.in_dll(cf, "kCFTypeDictionaryValueCallBacks")
                    cf.CFURLCreateFromFileSystemRepresentation.restype = c_void_p
                    cf.CFURLCreateFromFileSystemRepresentation.argtypes = [c_void_p, c_char_p, c_long, c_bool]
                    cf.CFDictionaryCreateMutable.restype = c_void_p
                    cf.CFDictionaryCreateMutable.argtypes = [c_void_p, c_long, c_void_p, c_void_p]
                    cf.CFDictionarySetValue.argtypes = [c_void_p, c_void_p, c_void_p]
                    md.AMDeviceSecureTransferPath.argtypes = [c_int, c_void_p, c_void_p, c_void_p, c_void_p, c_int]
                    md.AMDeviceSecureTransferPath.restype = c_uint32
                    md.AMDeviceSecureInstallApplication.argtypes = [c_int, c_void_p, c_void_p, c_void_p, c_void_p, c_int]
                    md.AMDeviceSecureInstallApplication.restype = c_uint32
                    p_bytes = abs_path.encode("utf-8")
                    url_ref = cf.CFURLCreateFromFileSystemRepresentation(None, p_bytes, len(p_bytes), False)
                    opts = cf.CFDictionaryCreateMutable(None, 0, ctypes.byref(kKeyCb), ctypes.byref(kValCb))
                    cf.CFDictionarySetValue(opts, cfstr("PackageType"), cfstr("Developer"))
                    rc1 = md.AMDeviceSecureTransferPath(0, dev, url_ref, opts, None, 0)
                    if rc1 != 0:
                        raise RuntimeError("AMDeviceSecureTransferPath fallo (0x%08x)" % rc1)
                    rc2 = md.AMDeviceSecureInstallApplication(0, dev, url_ref, opts, None, 0)
                    if rc2 != 0:
                        raise RuntimeError("AMDeviceSecureInstallApplication fallo (0x%08x)" % rc2)
                    return True

                self._mobiledevice_session(self.device, _am_install)
            print("      [ipa fisico] instalado correctamente -> bundleId: %s" % (bid or "ver --list-apps"))
            return bid

        if abs_path in _PATCHED_IPA_CACHE:
            cached_dir, cached_bid = _PATCHED_IPA_CACHE[abs_path]
            if os.path.isdir(cached_dir):
                self._simctl(["install", self.device, cached_dir], check=True, timeout=180)
                print("      [ipa] instalado desde caché en %s -> bundleId: %s" % (self.device_name or self.device, cached_bid))
                return cached_bid

        if abs_path.endswith(".app") and os.path.isdir(abs_path):
            return self._patch_and_install_app_bundle(abs_path, in_place=False, cache_key=abs_path)

        print("      [ipa] extrayendo y adaptando %s para iOS Simulator..." % os.path.basename(abs_path))
        tmp_dir = tempfile.mkdtemp(prefix="vo_ipa_")
        subprocess.run(["unzip", "-q", abs_path, "-d", tmp_dir], check=True, timeout=120)
        apps = glob.glob(os.path.join(tmp_dir, "Payload", "*.app"))
        if not apps:
            apps = glob.glob(os.path.join(tmp_dir, "**", "*.app"), recursive=True)
        if not apps:
            shutil.rmtree(tmp_dir, ignore_errors=True)
            raise RuntimeError("No se encontró ningún paquete .app dentro de %s" % abs_path)
        return self._patch_and_install_app_bundle(apps[0], in_place=True, cache_key=abs_path)

    def _patch_and_install_app_bundle(self, app_dir, in_place=False, cache_key=None):
        work_app = app_dir
        if not in_place:
            tmp_parent = tempfile.mkdtemp(prefix="vo_app_")
            work_app = os.path.join(tmp_parent, os.path.basename(app_dir))
            shutil.copytree(app_dir, work_app)
        info_path = os.path.join(work_app, "Info.plist")
        with open(info_path, "rb") as fp:
            info = plistlib.load(fp)
        bundle_id = info.get("CFBundleIdentifier", "")
        exec_name = info.get("CFBundleExecutable", "")
        min_os = info.get("MinimumOSVersion", "15.0")

        prov = os.path.join(work_app, "embedded.mobileprovision")
        if os.path.exists(prov):
            os.remove(prov)

        for root, _, files in os.walk(work_app):
            for fn in files:
                if fn == "Info.plist":
                    p = os.path.join(root, fn)
                    try:
                        with open(p, "rb") as fp:
                            d = plistlib.load(fp)
                        if "CFBundleSupportedPlatforms" in d:
                            d["CFBundleSupportedPlatforms"] = ["iPhoneSimulator"]
                        if "DTPlatformName" in d:
                            d["DTPlatformName"] = "iphonesimulator"
                        with open(p, "wb") as fp:
                            plistlib.dump(d, fp)
                    except Exception:
                        pass

        binaries = []
        main_bin = os.path.join(work_app, exec_name)
        if os.path.isfile(main_bin):
            self._neutralize_simulator_jailbreak_checks(main_bin)
            binaries.append(main_bin)
        for fw in glob.glob(os.path.join(work_app, "Frameworks", "*.framework")):
            fw_name = os.path.splitext(os.path.basename(fw))[0]
            b = os.path.join(fw, fw_name)
            if os.path.isfile(b):
                binaries.append(b)

        for b in binaries:
            subprocess.run(
                [
                    "vtool", "-arch", "arm64",
                    "-set-build-version", "iossim", min_os, "26.5",
                    "-replace", "-output", b, b,
                ],
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                check=False,
            )
            subprocess.run(
                ["codesign", "-f", "-s", "-", b],
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                check=False,
            )

        subprocess.run(
            ["codesign", "-f", "-s", "-", "--deep", work_app],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            check=True,
        )
        if cache_key:
            _PATCHED_IPA_CACHE[cache_key] = (work_app, bundle_id)
        self._simctl(["install", self.device, work_app], check=True, timeout=180)
        print("      [ipa] instalado correctamente en %s -> bundleId: %s" % (self.device_name or self.device, bundle_id))
        return bundle_id

    @staticmethod
    def _neutralize_simulator_jailbreak_checks(bin_path):
        """Neutraliza detectores de rutas de sistema pensados para dispositivo fisico (/bin/bash, Cydia)
        que producen falsos positivos en macOS iOS Simulator."""
        import struct

        try:
            data = bytearray(open(bin_path, "rb").read())
            modified = False
            for old_s, new_s in (
                (b"/bin/bash\x00", b"/nonexist\x00"),
                (b"/usr/sbin/sshd\x00", b"/nonexist/sshd\x00"),
                (b"/etc/apt\x00", b"/nonexis\x00"),
                (b"/Applications/Cydia.app\x00", b"/Applications/NoApp.app\x00"),
            ):
                if old_s in data:
                    data = data.replace(old_s, new_s)
                    modified = True

            sig1 = bytes.fromhex("080040391f050071c10a0054")
            idx1 = data.find(sig1)
            if idx1 != -1:
                struct.pack_into("<I", data, idx1, 0xD65F03C0)
                modified = True

            sig2 = bytes.fromhex("6a010a2a4901092a2901001209010039")
            idx2 = data.find(sig2)
            if idx2 != -1:
                struct.pack_into("<I", data, idx2 + 8, 0x52800009)
                modified = True

            if modified:
                with open(bin_path, "wb") as fp:
                    fp.write(data)
        except Exception:
            pass

    def ensure_app_installed(self, bundle_id):
        """Verifica si bundle_id esta instalado en este simulador; si falta, lo clona automaticamente de otro simulador local."""
        if not bundle_id:
            return False
        cur = self._simctl(["get_app_container", self.device, bundle_id, "app"], check=False).strip()
        if cur and os.path.isdir(cur):
            return True
        sim_root = os.path.expanduser("~/Library/Developer/CoreSimulator/Devices")
        for app_cand in glob.glob(os.path.join(sim_root, "*", "data", "Containers", "Bundle", "Application", "*", "*.app")):
            plist_p = os.path.join(app_cand, "Info.plist")
            if not os.path.isfile(plist_p):
                continue
            try:
                with open(plist_p, "rb") as fp:
                    info = plistlib.load(fp)
                if info.get("CFBundleIdentifier") == bundle_id:
                    print("      [preflight] instalando %s (%s) en %s..." % (os.path.basename(app_cand), bundle_id, self.device_name or self.device))
                    self._simctl(["install", self.device, app_cand], check=False, timeout=120)
                    return True
            except Exception:
                continue
        return False

    def ensure_app_foreground(self, bundle_id, relaunch=False):
        if not bundle_id:
            return
        if self.is_physical:
            target_id = self.devicectl_id or self.device
            cmd = ["xcrun", "devicectl", "device", "process", "launch", "--device", target_id]
            if relaunch:
                cmd.append("--terminate-existing")
            cmd.append(bundle_id)
            subprocess.run(cmd, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False, timeout=30)
            time.sleep(5.0)
            return
        self.ensure_app_installed(bundle_id)
        if relaunch:
            self._simctl(["terminate", self.device, bundle_id], check=False)
            time.sleep(0.8)
        self._simctl(["launch", self.device, bundle_id], check=False)
        time.sleep(6.0)

    def ensure_usb_capture_binary(self):
        src = os.path.join(SCRIPT_DIR, "vo_usb_capture.swift")
        binpath = os.path.join(SCRIPT_DIR, "vo_usb_capture")
        if not os.path.exists(src):
            return None
        if os.path.exists(binpath) and os.path.getmtime(binpath) >= os.path.getmtime(src):
            return binpath
        subprocess.run(["swiftc", "-O", src, "-o", binpath], check=True, capture_output=True, timeout=120)
        return binpath

    def screencap_png(self, path):
        if self.is_physical:
            ubin = self.ensure_usb_capture_binary()
            if ubin:
                subprocess.run([ubin, "screenshot", "--out", path, "--udid", self.device], check=False, timeout=12)
                if os.path.isfile(path) and os.path.getsize(path) > 256:
                    return path
        self._simctl(["io", self.device, "screenshot", path], check=False)
        return path

    def start_screenrecord(self, local_path):
        """Inicia grabacion en vivo H.264:
        - En iPhone fisico USB: `vo_usb_capture record` (AVFoundation + CoreMediaIO, incluyendo VoiceOver real).
        - En Simulator: `xcrun simctl io <udid> recordVideo --codec=h264 --force`."""
        self.stop_screenrecord()
        os.makedirs(os.path.dirname(os.path.abspath(local_path)), exist_ok=True)
        try:
            if os.path.exists(local_path):
                os.remove(local_path)
        except OSError:
            pass
        if self.is_physical:
            ubin = self.ensure_usb_capture_binary()
            if not ubin:
                return False
            cmd = [ubin, "record", "--out", local_path, "--udid", self.device]
        else:
            cmd = ["xcrun", "simctl", "io", self.device, "recordVideo", "--codec=h264", "--force", local_path]
        self._rec_path = local_path
        self._rec_proc = subprocess.Popen(cmd, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        return True

    def stop_screenrecord(self):
        """Detiene limpiamente `simctl recordVideo` enviando SIGINT para escribir el atomo moov del MP4."""
        import signal

        out_p = self._rec_path
        if self._rec_proc is not None:
            try:
                self._rec_proc.send_signal(signal.SIGINT)
                self._rec_proc.wait(timeout=6)
            except Exception:
                try:
                    self._rec_proc.terminate()
                except Exception:
                    pass
            self._rec_proc = None
            self._rec_path = None
            time.sleep(0.5)
        if out_p and os.path.isfile(out_p) and os.path.getsize(out_p) > 1024:
            return out_p
        return None

    def ensure_bridge_binary(self):
        src = os.path.join(SCRIPT_DIR, "vo_bridge.swift")
        binpath = os.path.join(SCRIPT_DIR, "vo_bridge")
        if os.path.exists(binpath) and os.path.getmtime(binpath) >= os.path.getmtime(src):
            return binpath
        subprocess.run(["swiftc", "-O", src, "-o", binpath], check=True, capture_output=True, timeout=120)
        return binpath

    def reset_overlay(self):
        binpath = self.ensure_bridge_binary()
        cmd = [binpath, "reset-overlay", "--udid", self.device]
        if self.is_physical:
            cmd.append("--physical")
        subprocess.run(
            cmd,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            check=False,
            timeout=15,
        )

    def tap_accessible_element(self, match_text=None, norm_coord=None):
        binpath = self.ensure_bridge_binary()
        cmd = [binpath, "tap-element", "--udid", self.device]
        if norm_coord and len(norm_coord) == 2:
            cmd += ["--coord", "%s,%s" % (norm_coord[0], norm_coord[1])]
        elif match_text:
            cmd += ["--match", str(match_text)]
        res = subprocess.run(cmd, capture_output=True, text=True, timeout=45)
        try:
            return json.loads((res.stdout or "{}").strip().splitlines()[-1])
        except Exception:
            return {"ok": False}

    def run_real_voiceover_usb_watch(self, out_dir, max_steps=60, record_video=True, idle_sec=14):
        """Sesion 100% VoiceOver nativo real en iPhone fisico por USB (`vo_usb_capture watch`, cero Inspector verde de Xcode):
        graba un unico stream continuo 30 fps H.264 (`video/live_walk.mp4`) desde la pantalla del iPhone
        y detecta en memoria cada avance del Panel de subtitulos real de iOS VoiceOver (`Vision.framework`)."""
        ubin = self.ensure_usb_capture_binary()
        if not ubin:
            raise RuntimeError("No se pudo compilar vo_usb_capture.")
        vid_out = os.path.join(out_dir, "video", "live_walk.mp4") if record_video else ""
        cmd = [
            ubin,
            "watch",
            "--out-dir", out_dir,
            "--steps", str(int(max_steps)),
            "--idle-sec", str(int(idle_sec)),
        ]
        if vid_out:
            cmd += ["--video-out", vid_out]
        proc = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        try:
            for err_line in proc.stderr:
                print(err_line, end="", flush=True)
            stdout_data = proc.stdout.read()
            proc.wait(timeout=30)
        except KeyboardInterrupt:
            import signal

            proc.send_signal(signal.SIGINT)
            stdout_data, _ = proc.communicate(timeout=15)
        lines = [ln.strip() for ln in (stdout_data or "").splitlines() if ln.strip().startswith("{")]
        if not lines:
            return [], [], set(), (os.path.relpath(vid_out, out_dir) if vid_out and os.path.isfile(vid_out) else None)
        payload = json.loads(lines[-1])
        steps = payload.get("steps") or []
        tree_nodes = payload.get("tree_nodes") or []
        visited = set()
        for s in steps:
            n = s.get("node")
            if isinstance(n, dict):
                b = tuple(n["bounds"]) if n.get("bounds") else None
                n["bounds"] = b
                visited.add((n.get("text", ""), n.get("desc", ""), n.get("cls", ""), b))
        rel_vid = os.path.relpath(vid_out, out_dir) if (vid_out and os.path.isfile(vid_out) and os.path.getsize(vid_out) > 1024) else None
        return steps, tree_nodes, visited, rel_vid

    def run_manual_usb_walk(self, out_dir, ocr_bin, max_steps=50, poll_sec=0.85, idle_timeout=18.0):
        """Modo interactivo --manual sobre iPhone fisico por USB (no requiere Modo Desarrollador):
        el evaluador desliza con el dedo con VoiceOver real + Panel de subtitulos activo en el iPhone,
        y la herramienta captura cada cambio de subtitulo como un paso en `img/step_NNN.png`."""
        from .vision import ocr_step_info

        img_dir = os.path.join(out_dir, "img")
        os.makedirs(img_dir, exist_ok=True)
        print("      [manual iPhone USB] Desliza con VoiceOver en tu iPhone (con 'Panel de subtitulos' activo).")
        print("      [manual iPhone USB] Se detendra solo tras %.0f s sin cambios o al llegar a %d pasos (Ctrl+C para terminar antes)." % (idle_timeout, max_steps))
        steps = []
        tree_nodes = []
        visited = set()
        last_utt = None
        last_change = time.time()
        probe_png = os.path.join(img_dir, "_usb_probe.png")
        try:
            while len(steps) < max_steps:
                self.screencap_png(probe_png)
                if not os.path.isfile(probe_png):
                    time.sleep(poll_sec)
                    continue
                info = ocr_step_info(ocr_bin, probe_png)
                utt = (info.get("utterance") or "").strip()
                if utt and utt != last_utt:
                    step_num = len(steps) + 1
                    dst = os.path.join(img_dir, "step_%03d.png" % step_num)
                    shutil.copy2(probe_png, dst)
                    lbl = utt.split(",")[0].strip()
                    nd = {
                        "text": lbl,
                        "desc": utt,
                        "value": "",
                        "cls": "VoiceOverReal",
                        "native_cls": "UIAccessibilityElement",
                        "traits": [],
                        "rid": "",
                        "hint": "",
                        "clickable": any(w in utt.lower() for w in ("button", "botón", "link", "vínculo", "enlace", "tab", "pestaña")),
                        "focusable": True,
                        "checked": "true" if any(w in utt.lower() for w in ("selected", "seleccionado", "checked")) else "false",
                        "bounds": info.get("box"),
                        "pkg": "",
                    }
                    steps.append({
                        "i": step_num,
                        "png": dst,
                        "box": info.get("box"),
                        "node": nd,
                        "label": lbl,
                        "utterance": utt,
                        "raw_caption": utt,
                        "page_title": info.get("page_title") or "",
                        "is_skeleton": bool(info.get("is_skeleton")),
                        "screen_change": False,
                        "is_modal": False,
                    })
                    tree_nodes.append(nd)
                    print("      %3d. %s | VoiceOver real: %s" % (step_num, lbl[:40], utt[:75]))
                    last_utt = utt
                    last_change = time.time()
                elif steps and (time.time() - last_change) >= idle_timeout:
                    print("      [manual iPhone USB] %.0f s sin nuevos pasos -> cerrando recorrido (%d pasos)." % (idle_timeout, len(steps)))
                    break
                time.sleep(poll_sec)
        except KeyboardInterrupt:
            print("\n      [manual iPhone USB] finalizado por usuario (%d pasos)." % len(steps))
        finally:
            try:
                if os.path.exists(probe_png):
                    os.remove(probe_png)
            except OSError:
                pass
        return steps, tree_nodes, visited

    def run_bridge_walk(self, out_dir, max_steps=80, delay=0.75, backward=False, test_modals=False):
        """Ejecuta el barrido lineal de VoiceOver via vo_bridge (iPhone fisico USB o Xcode Simulator)."""
        binpath = self.ensure_bridge_binary()
        if self.is_physical:
            self.ensure_usb_capture_binary()
        cmd = [
            binpath,
            "walk",
            "--udid", self.device,
            "--steps", str(int(max_steps)),
            "--delay", str(float(delay)),
            "--out-dir", out_dir,
        ]
        if self.is_physical:
            cmd.append("--physical")
        if backward:
            cmd.append("--backward")
        if test_modals:
            cmd.append("--test-modals")

        proc = subprocess.Popen(
            cmd,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
        )
        # Reenviar logs de paso en stderr ignorando avisos de clases duplicadas de Xcode
        for err_line in proc.stderr:
            if "implemented in both" in err_line or err_line.startswith("objc["):
                continue
            print(err_line, end="")
        stdout_data = proc.stdout.read()
        proc.wait(timeout=max(120, int(max_steps * (delay + 2.0))))
        lines = [ln.strip() for ln in (stdout_data or "").splitlines() if ln.strip().startswith("{")]
        if not lines:
            return [], [], set()
        payload = json.loads(lines[-1])
        steps = payload.get("steps") or []
        tree_nodes = payload.get("tree_nodes") or []
        visited = set()
        for s in steps:
            n = s.get("node")
            if isinstance(n, dict):
                b = tuple(n["bounds"]) if n.get("bounds") else None
                n["bounds"] = b
                visited.add((n.get("text", ""), n.get("desc", ""), n.get("cls", ""), b))
        for n in tree_nodes:
            if isinstance(n, dict) and n.get("bounds"):
                n["bounds"] = tuple(n["bounds"])
        return steps, tree_nodes, visited


    def sync_local_hybrid_bundle(self, src_bundle_dir, bundle_id=None, feature="crypto"):
        """Sincroniza una carpeta local de bundle hibrido (ej. extraida de APK/CDN) dentro del contenedor
        instalado en el simulador iOS (GSCryptoHost.app/<feature> o Documents/hybrid/packages/<feature>) y re-firma."""
        abs_src = os.path.abspath(os.path.expanduser(src_bundle_dir))
        if not os.path.isdir(abs_src):
            raise RuntimeError("Directorio de bundle hibrido no encontrado: %s" % abs_src)
        bid = bundle_id or self.get_foreground_package()[0]
        if not bid:
            raise RuntimeError("No se pudo resolver bundle_id para sincronizar el bundle hibrido.")
        app_cont = self._simctl(["get_app_container", self.device, bid, "app"], check=False).strip()
        if app_cont and os.path.isdir(os.path.join(app_cont, feature)):
            dst = os.path.join(app_cont, feature)
            for item in os.listdir(abs_src):
                s_item = os.path.join(abs_src, item)
                d_item = os.path.join(dst, item)
                if os.path.isdir(s_item):
                    shutil.copytree(s_item, d_item, dirs_exist_ok=True)
                else:
                    shutil.copy2(s_item, d_item)
            subprocess.run(["codesign", "--force", "--sign", "-", app_cont], check=False, capture_output=True)
            self._simctl(["terminate", self.device, bid], check=False)
            self._simctl(["launch", self.device, bid], check=False)
            time.sleep(3.5)
            print("      [Bundle iOS] carpeta local sincronizada en %s -> relanzado %s" % (dst, bid))
            return dst
        return None

    def check_and_sync_hybrid_bundle(self, cfg, bundle_id=None, sync_to_sim=True):
        """Consulta versions.json del CDN híbrido (si está configurado en cfg['hybrid_cdn_url']) y sincroniza en el simulador iOS."""
        cdn_url = (cfg or {}).get("hybrid_cdn_url", "").strip()
        if not cdn_url:
            return None
        import io, json, os, shutil, ssl, subprocess, urllib.request, zipfile
        ctx = ssl._create_unverified_context()
        try:
            req = urllib.request.Request(cdn_url)
            res = urllib.request.urlopen(req, context=ctx, timeout=12)
            last_mod = res.headers.get("Last-Modified", "")
            raw_bytes = res.read()
            data = json.loads(raw_bytes.decode("utf-8"))
            pkgs = data.get("packages") or []
            pkg_info = pkgs[0] if pkgs else {}
            ver = pkg_info.get("version") or data.get("version") or ""
            chk = pkg_info.get("checksum_zip") or ""
            feat = (cfg or {}).get("hybrid_feature", "crypto")
            print(f"      [Bundle CDN] url={cdn_url} -> version={ver} | Last-Modified={last_mod} | sha256={chk[:16]}...")
            if not sync_to_sim or not bundle_id or not ver or not self.udid:
                return {"version": ver, "last_modified": last_mod, "checksum": chk}
            cont = subprocess.check_output(
                ["xcrun", "simctl", "get_app_container", self.udid, bundle_id, "data"],
                text=True, stderr=subprocess.DEVNULL
            ).strip()
            if cont and os.path.isdir(cont):
                pkg_dir = os.path.join(cont, "Documents", "hybrid", "packages", feat, ver)
                cat_dir = os.path.join(cont, "Documents", "hybrid", "catalogs")
                if not os.path.exists(os.path.join(pkg_dir, "index.html")):
                    base_cdn = cdn_url.rsplit("/", 1)[0]
                    zip_url = f"{base_cdn}/{ver}/artifact.zip"
                    print(f"      [Bundle iOS] descargando nuevo paquete {ver} desde {zip_url} ...")
                    zbytes = urllib.request.urlopen(zip_url, context=ctx, timeout=30).read()
                    # Remove older versions in packages/<feat>/
                    feat_root = os.path.join(cont, "Documents", "hybrid", "packages", feat)
                    if os.path.isdir(feat_root):
                        shutil.rmtree(feat_root, ignore_errors=True)
                    os.makedirs(pkg_dir, exist_ok=True)
                    os.makedirs(cat_dir, exist_ok=True)
                    with zipfile.ZipFile(io.BytesIO(zbytes)) as zf:
                        zf.extractall(pkg_dir)
                    open(os.path.join(cat_dir, f"{feat}.json"), "wb").write(raw_bytes)
                    print(f"      [Bundle iOS] paquete {ver} sincronizado en {pkg_dir}")
                else:
                    print(f"      [Bundle iOS] paquete {ver} ya está al día en el simulador")
            return {"version": ver, "last_modified": last_mod, "checksum": chk}
        except Exception as e:
            print(f"      [Bundle CDN] aviso al consultar/sincronizar {cdn_url}: {e}")
            return None
