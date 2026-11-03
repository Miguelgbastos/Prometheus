#!/usr/bin/env python3
"""Read-only distribution gate. Never signs, uploads, changes profiles or data."""
import json
import pathlib
import plistlib
import subprocess
import sys
import tempfile
import zipfile
import stat

TEAM = "NS65NRP625"
BUNDLES = {"com.miguelbastos.prometheus", "com.miguelbastos.prometheus.mac"}


def kvstore_failures(entitlements, bundle_id):
    # A provisioning profile may authorize TEAM.*, but a signed application
    # must resolve that permission to the explicit store configured by us.
    key = "com.apple.developer.ubiquity-kvstore-identifier"
    value = entitlements.get(key)
    if value is not None and value != f"{TEAM}.{bundle_id}":
        return ["Identificador iCloud KVS não está explícito para este aplicativo."]
    return []


def mac_metadata_failures(info):
    if info.get("LSApplicationCategoryType") != "public.app-category.productivity":
        return ["Categoria de produtividade do aplicativo Mac ausente ou inválida."]
    return []


def inspect(archive):
    failures = []
    apps = list((archive / "Products" / "Applications").glob("*.app"))
    if len(apps) != 1:
        return {"readyForDistribution": False, "failures": ["Archive precisa conter um único aplicativo."]}
    return inspect_bundle(apps[0])


def inspect_bundle(app):
    failures = []
    mac = (app / "Contents").is_dir()
    resources = app / "Contents" / "Resources" if mac else app
    info_path = app / "Contents" / "Info.plist" if mac else app / "Info.plist"
    info = plistlib.loads(info_path.read_bytes())
    if mac:
        failures.extend(mac_metadata_failures(info))
    if info.get("CFBundleIdentifier") not in BUNDLES:
        failures.append("Bundle identifier inesperado.")
    if not info.get("CFBundleVersion") or not info.get("CFBundleShortVersionString"):
        failures.append("Versão ou número de build ausente.")
    privacy = resources / "PrivacyInfo.xcprivacy"
    if not privacy.is_file():
        failures.append("Manifesto de privacidade não empacotado.")
    else:
        value = plistlib.loads(privacy.read_bytes())
        if value.get("NSPrivacyTracking") is not False:
            failures.append("Declaração de rastreamento inesperada.")
        categories = {row.get("NSPrivacyAccessedAPIType") for row in value.get("NSPrivacyAccessedAPITypes", [])}
        if not {"NSPrivacyAccessedAPICategoryUserDefaults", "NSPrivacyAccessedAPICategoryFileTimestamp"} <= categories:
            failures.append("Declarações de APIs locais incompletas.")
    verify = subprocess.run(["/usr/bin/codesign", "--verify", "--deep", "--strict", str(app)], capture_output=True)
    if verify.returncode:
        failures.append("Assinatura do pacote não validada.")
    authority = subprocess.run(["/usr/bin/codesign", "-dvv", str(app)], capture_output=True, text=True)
    if not any(line.startswith(("Authority=Apple Distribution:", "Authority=3rd Party Mac Developer Application:"))
               for line in authority.stderr.splitlines()):
        failures.append("Certificado de distribuição da Apple não confirmado.")
    signature = subprocess.run(["/usr/bin/codesign", "-d", "--entitlements", ":-", str(app)], capture_output=True)
    try:
        entitlements = plistlib.loads(signature.stdout)
    except (plistlib.InvalidFileException, ValueError):
        entitlements = {}
    if entitlements.get("com.apple.developer.team-identifier") != TEAM:
        failures.append("Equipe de assinatura não confirmada.")
    failures.extend(kvstore_failures(entitlements, info.get("CFBundleIdentifier")))
    if entitlements.get("get-task-allow") or entitlements.get("com.apple.security.get-task-allow"):
        failures.append("Pacote ainda permite depuração.")
    if entitlements.get("com.apple.developer.icloud-container-environment") != "Production":
        failures.append("CloudKit não está assinado para Production.")
    if not mac:
        profile = subprocess.run(["/usr/bin/security", "cms", "-D", "-i", str(app / "embedded.mobileprovision")], capture_output=True)
        try:
            value = plistlib.loads(profile.stdout)
        except (ValueError, plistlib.InvalidFileException):
            value = {}
        if value.get("TeamIdentifier") != [TEAM] or "ProvisionedDevices" in value or value.get("ProvisionsAllDevices"):
            failures.append("Perfil App Store da equipe não confirmado.")
        extensions = list((app / "PlugIns").glob("*.appex"))
        if len(extensions) != 1:
            failures.append("Extensão de Atividade ao Vivo ausente ou duplicada.")
        for extension in extensions:
            metadata = plistlib.loads((extension / "Info.plist").read_bytes())
            if metadata.get("CFBundleVersion") != info.get("CFBundleVersion"):
                failures.append("Build da extensão difere do aplicativo.")
    return {"readyForDistribution": not failures, "bundleID": info.get("CFBundleIdentifier"),
            "version": info.get("CFBundleShortVersionString"), "build": info.get("CFBundleVersion"),
            "failures": failures,
            "remainingExternalChecks": ["Schema CloudKit em Production", "Cadastro e processamento no App Store Connect",
                                        "Informações de teste e privacidade", "Testes físicos documentados"]}


def inspect_ipa(path):
    with zipfile.ZipFile(path) as package, tempfile.TemporaryDirectory(prefix="prometheus-release-check-") as folder:
        entries = package.infolist()
        if len(entries) > 20_000 or sum(e.file_size for e in entries) > 2 * 1024**3:
            raise ValueError()
        for entry in entries:
            name = pathlib.PurePosixPath(entry.filename)
            if (name.is_absolute() or ".." in name.parts or "\\" in entry.filename
                    or stat.S_ISLNK(entry.external_attr >> 16)):
                raise ValueError()
        package.extractall(folder)
        apps = list((pathlib.Path(folder) / "Payload").glob("*.app"))
        if len(apps) != 1:
            raise ValueError()
        return inspect_bundle(apps[0])


if __name__ == "__main__":
    try:
        if len(sys.argv) != 2:
            raise ValueError()
        path = pathlib.Path(sys.argv[1])
        result = inspect_ipa(path) if path.suffix == ".ipa" else inspect(path)
    except (OSError, ValueError, plistlib.InvalidFileException, zipfile.BadZipFile):
        result = {"readyForDistribution": False, "failures": ["Não foi possível ler o archive completo."]}
    print(json.dumps(result, ensure_ascii=False, indent=2))
    sys.exit(0 if result["readyForDistribution"] else 1)
