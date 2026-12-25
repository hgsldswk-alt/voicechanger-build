"""Render VoiceChanger export options using values supplied by the release job."""
import os
from pathlib import Path
import plistlib
import sys

data = plistlib.loads(Path(__file__).with_name("ExportOptions.plist").read_bytes())
data["teamID"] = os.environ["TEAM_ID"]
app_id = os.environ.get("APP_ID", "com.hgsldswk.voicechanger")
profiles = dict(data.get("provisioningProfiles", {}))  # 12-06：保留扩展描述文件（原先整表覆盖，训练计时 #19 导出失败）
profiles[app_id] = (os.environ.get("APP_PROFILE") or "VoiceChanger AppStore")
data["provisioningProfiles"] = profiles
sys.stdout.buffer.write(plistlib.dumps(data))
