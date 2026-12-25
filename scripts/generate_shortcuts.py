#!/usr/bin/env python3
"""Generate and sign two ready-to-import macOS Shortcut templates for OpenStage Daily Rhythm.

Outputs:
  - OpenStage 睡前模式.shortcut
  - OpenStage 晨起恢复.shortcut
to both:
  - ~/Library/Application Support/OpenStage/daily-rhythm/shortcuts/
  - ~/.local-preview/builds/openstage-shortcuts/
"""

from __future__ import annotations

import pathlib
import plistlib
import subprocess
import sys
import tempfile
import uuid


def build_shortcut_plist(
    *,
    comment_text: str,
    volume_level: float,
    notification_title: str,
    notification_body: str,
    glyph_number: int,
    color_number: int,
) -> dict:
    return {
        "WFWorkflowMinimumClientVersionString": "900",
        "WFWorkflowMinimumClientVersion": 900,
        "WFWorkflowIcon": {
            "WFWorkflowIconStartColor": color_number,
            "WFWorkflowIconGlyphNumber": glyph_number,
        },
        "WFWorkflowClientVersion": "2700.0",
        "WFWorkflowOutputContentItemClasses": [],
        "WFWorkflowHasOutputFallback": False,
        "WFWorkflowActions": [
            {
                "WFWorkflowActionIdentifier": "is.workflow.actions.comment",
                "WFWorkflowActionParameters": {
                    "WFCommentActionText": comment_text,
                },
            },
            {
                "WFWorkflowActionIdentifier": "is.workflow.actions.setvolume",
                "WFWorkflowActionParameters": {
                    "WFVolume": volume_level,
                    "UUID": str(uuid.uuid4()).upper(),
                },
            },
            {
                "WFWorkflowActionIdentifier": "is.workflow.actions.notification",
                "WFWorkflowActionParameters": {
                    "WFNotificationActionTitle": notification_title,
                    "WFNotificationActionBody": notification_body,
                    "UUID": str(uuid.uuid4()).upper(),
                },
            },
        ],
        "WFWorkflowInputContentItemClasses": [
            "WFStringContentItem",
        ],
        "WFWorkflowImportQuestions": [],
        "WFWorkflowTypes": [
            "NCWidget",
            "WatchKit",
        ],
        "WFQuickActionSurfaces": [],
        "WFWorkflowHasShortcutInputVariables": False,
    }


def sign_shortcut(payload: dict, output_path: pathlib.Path) -> None:
    output_path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="openstage-sc-") as tmp:
        raw_path = pathlib.Path(tmp) / f"{output_path.stem}.unsigned.shortcut"
        with raw_path.open("wb") as fp:
            plistlib.dump(payload, fp, fmt=plistlib.FMT_BINARY)
        cmd = [
            "/usr/bin/shortcuts",
            "sign",
            "--mode",
            "anyone",
            "--input",
            str(raw_path),
            "--output",
            str(output_path),
        ]
        result = subprocess.run(cmd, capture_output=True, text=True, check=False)
        if result.returncode != 0:
            raise RuntimeError(
                f"shortcuts sign failed for {output_path.name} "
                f"(exit {result.returncode}): {result.stderr.strip()}"
            )
    if not output_path.exists() or output_path.stat().st_size == 0:
        raise RuntimeError(f"Signed shortcut output missing or empty: {output_path}")
    output_path.chmod(0o644)


def main() -> int:
    home = pathlib.Path.home()
    destinations = [
        home / "Library" / "Application Support" / "OpenStage" / "daily-rhythm" / "shortcuts",
        home / ".local-preview" / "builds" / "openstage-shortcuts",
    ]

    templates = [
        (
            "OpenStage 睡前模式.shortcut",
            build_shortcut_plist(
                comment_text=(
                    "OpenStage 睡前软着陆模板：默认调低系统音量并发送提醒。"
                    "导入后请在上方添加「设定专注模式 → 将『睡眠』设为打开」"
                    "以通过 iCloud 同步触发 iPhone 灰阶与低亮度自动化。"
                ),
                volume_level=0.25,
                notification_title="OpenStage 睡前模式已启动",
                notification_body="手机放离床边、挂灯调暖或关闭，准备安心休息。",
                glyph_number=59771,
                color_number=4271458815,
            ),
        ),
        (
            "OpenStage 晨起恢复.shortcut",
            build_shortcut_plist(
                comment_text=(
                    "OpenStage 晨起恢复模板：默认恢复系统音量并发送晨间提醒。"
                    "导入后请在上方添加「设定专注模式 → 将『睡眠』设为关闭」"
                    "以同步恢复 iPhone 正常显示。"
                ),
                volume_level=0.55,
                notification_title="早安，新的一天开始",
                notification_body="喝杯温水，先晒 10 分钟自然光，再开始今天的第一步。",
                glyph_number=59761,
                color_number=4292093695,
            ),
        ),
    ]

    for filename, payload in templates:
        for dest_dir in destinations:
            out_path = dest_dir / filename
            sign_shortcut(payload, out_path)
            print(f"SIGNED {out_path} ({out_path.stat().st_size} bytes)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
