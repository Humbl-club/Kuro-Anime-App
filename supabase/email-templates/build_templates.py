#!/usr/bin/env python3
"""Generate and self-check Kuro's 13 gallery-white monochrome Resend auth email templates."""

from __future__ import annotations

from dataclasses import dataclass
from html import escape
from pathlib import Path
from typing import Sequence

OUT_DIR = Path(__file__).resolve().parent

SERIF = "Georgia, 'Times New Roman', Times, serif"
SANS = "-apple-system, BlinkMacSystemFont, 'Helvetica Neue', Helvetica, Arial, sans-serif"


@dataclass(frozen=True)
class TemplateSpec:
    filename: str
    title: str
    kicker: str
    heading: str
    body_paragraphs: Sequence[str]
    kind: str  # "action" | "code" | "notice"
    cta_label: str = ""
    expiry_note: str = ""
    detail_rows: Sequence[tuple[str, str]] = ()
    required_vars: Sequence[str] = ()
    safety_note: str = ""


TEMPLATES: tuple[TemplateSpec, ...] = (
    TemplateSpec(
        filename="confirmation.html",
        title="Confirm your email — Kuro",
        kicker="Account Confirmation",
        heading="Confirm your email address.",
        body_paragraphs=(
            "Welcome to Kuro — your private space for anime, manga, clubs, and release tracking.",
            "Confirm this email address to finish activating your account and sync your library across devices.",
        ),
        kind="action",
        cta_label="Confirm email address",
        expiry_note="This link expires in 1 hour. You can safely open it on the iPhone or iPad where you signed up.",
        required_vars=("{{ .ConfirmationURL }}",),
        safety_note="If you did not create a Kuro account, you can ignore this email.",
    ),
    TemplateSpec(
        filename="recovery.html",
        title="Reset your password — Kuro",
        kicker="Password Reset",
        heading="Reset your Kuro password.",
        body_paragraphs=(
            "We received a request to choose a new password for your Kuro account.",
            "Open the link below on the device where you started the reset to set a new password.",
        ),
        kind="action",
        cta_label="Choose a new password",
        expiry_note="This link expires in 1 hour and works once.",
        required_vars=("{{ .ConfirmationURL }}",),
        safety_note="If you did not ask to reset your password, nothing has changed and you can ignore this email.",
    ),
    TemplateSpec(
        filename="email_change.html",
        title="Confirm your new email — Kuro",
        kicker="Email Change",
        heading="Confirm your new email address.",
        body_paragraphs=(
            "You asked to update the email address on your Kuro account.",
            "Confirm this change below so your library, lists, and sign-in credentials stay linked to you.",
        ),
        kind="action",
        cta_label="Confirm new email",
        expiry_note="This link expires in 1 hour.",
        required_vars=("{{ .ConfirmationURL }}",),
        safety_note="If you did not request an email change, ignore this message and review your password in Profile.",
    ),
    TemplateSpec(
        filename="magic_link.html",
        title="Your Kuro sign-in link",
        kicker="Sign-In Link",
        heading="Sign in to Kuro.",
        body_paragraphs=(
            "Use the single-use sign-in link below to open your Kuro account.",
        ),
        kind="action",
        cta_label="Sign in to Kuro",
        expiry_note="This link expires in 1 hour and can only be used once.",
        required_vars=("{{ .ConfirmationURL }}",),
        safety_note="If you did not request this sign-in link, you can safely ignore this email.",
    ),
    TemplateSpec(
        filename="invite.html",
        title="You’re invited to Kuro",
        kicker="Invitation",
        heading="You’re invited to Kuro.",
        body_paragraphs=(
            "Your Kuro invitation is ready. Accept below to create your account and start curating your anime and manga.",
        ),
        kind="action",
        cta_label="Accept invitation",
        expiry_note="This link expires in 1 hour.",
        required_vars=("{{ .ConfirmationURL }}",),
        safety_note="If you were not expecting an invitation, you can ignore this email.",
    ),
    TemplateSpec(
        filename="reauthentication.html",
        title="Your Kuro verification code",
        kicker="Security Verification",
        heading="Confirm it’s you.",
        body_paragraphs=(
            "Enter this 6-digit verification code in Kuro to confirm your sensitive account action.",
        ),
        kind="code",
        expiry_note="This code expires in 10 minutes. Never share it with anyone.",
        required_vars=("{{ .Token }}",),
        safety_note="If you did not request this code, change your password right away and contact support.",
    ),
    TemplateSpec(
        filename="password_changed.html",
        title="Your Kuro password was changed",
        kicker="Security Notice",
        heading="Your password was changed.",
        body_paragraphs=(
            "This is a confirmation that the password for your Kuro account has just been updated.",
        ),
        kind="notice",
        detail_rows=(("Account", "{{ .Email }}"),),
        required_vars=("{{ .Email }}",),
        safety_note="If you made this change, no further action is needed. If not, reset your password immediately and write to contact@lazy.space.",
    ),
    TemplateSpec(
        filename="email_changed.html",
        title="Your Kuro email address was changed",
        kicker="Security Notice",
        heading="Your email address was changed.",
        body_paragraphs=(
            "The primary email address linked to your Kuro account has been updated.",
        ),
        kind="notice",
        detail_rows=(
            ("Previous email", "{{ .OldEmail }}"),
            ("New email", "{{ .Email }}"),
        ),
        required_vars=("{{ .Email }}", "{{ .OldEmail }}"),
        safety_note="If you did not authorize this change, contact contact@lazy.space right away.",
    ),
    TemplateSpec(
        filename="phone_changed.html",
        title="Your Kuro phone number was changed",
        kicker="Security Notice",
        heading="Your phone number was changed.",
        body_paragraphs=(
            "The phone number attached to your Kuro account has been updated.",
        ),
        kind="notice",
        detail_rows=(
            ("Account", "{{ .Email }}"),
            ("Previous phone", "{{ .OldPhone }}"),
            ("New phone", "{{ .Phone }}"),
        ),
        required_vars=("{{ .Email }}", "{{ .OldPhone }}", "{{ .Phone }}"),
        safety_note="If you did not authorize this change, reset your password and write to contact@lazy.space immediately.",
    ),
    TemplateSpec(
        filename="identity_linked.html",
        title="A sign-in method was linked to Kuro",
        kicker="Security Notice",
        heading="A sign-in method was linked.",
        body_paragraphs=(
            "A new external sign-in provider has been connected to your Kuro account.",
        ),
        kind="notice",
        detail_rows=(
            ("Account", "{{ .Email }}"),
            ("Provider", "{{ .Provider }}"),
        ),
        required_vars=("{{ .Email }}", "{{ .Provider }}"),
        safety_note="If this wasn’t you, reset your password immediately and contact contact@lazy.space.",
    ),
    TemplateSpec(
        filename="identity_unlinked.html",
        title="A sign-in method was unlinked from Kuro",
        kicker="Security Notice",
        heading="A sign-in method was unlinked.",
        body_paragraphs=(
            "An external sign-in provider has been disconnected from your Kuro account.",
        ),
        kind="notice",
        detail_rows=(
            ("Account", "{{ .Email }}"),
            ("Provider", "{{ .Provider }}"),
        ),
        required_vars=("{{ .Email }}", "{{ .Provider }}"),
        safety_note="If this wasn’t you, reset your password immediately and contact contact@lazy.space.",
    ),
    TemplateSpec(
        filename="mfa_factor_enrolled.html",
        title="Two-factor authentication enabled — Kuro",
        kicker="Security Notice",
        heading="Two-factor authentication enabled.",
        body_paragraphs=(
            "A new two-factor authentication method was added to protect your Kuro account.",
        ),
        kind="notice",
        detail_rows=(
            ("Account", "{{ .Email }}"),
            ("Factor", "{{ .FactorType }}"),
        ),
        required_vars=("{{ .Email }}", "{{ .FactorType }}"),
        safety_note="If this wasn’t you, reset your password immediately and write to contact@lazy.space.",
    ),
    TemplateSpec(
        filename="mfa_factor_unenrolled.html",
        title="Two-factor authentication removed — Kuro",
        kicker="Security Notice",
        heading="Two-factor authentication removed.",
        body_paragraphs=(
            "A two-factor authentication method was removed from your Kuro account.",
        ),
        kind="notice",
        detail_rows=(
            ("Account", "{{ .Email }}"),
            ("Factor", "{{ .FactorType }}"),
        ),
        required_vars=("{{ .Email }}", "{{ .FactorType }}"),
        safety_note="If you did not remove two-factor authentication, reset your password right away and write to contact@lazy.space.",
    ),
)


def render_template(spec: TemplateSpec) -> str:
    paragraphs_html = "\n".join(
        f'          <p style="margin:0 0 14px;font-family:{SANS};font-size:15px;line-height:1.62;color:#4A4A4A;">{escape(p)}</p>'
        for p in spec.body_paragraphs
    )

    interactive_block = ""
    if spec.kind == "action":
        interactive_block = f"""
          <table role="presentation" cellpadding="0" cellspacing="0" border="0" style="margin:24px 0 18px;">
            <tr>
              <td align="center" bgcolor="#181818" style="border-radius:999px;background-color:#181818;">
                <a href="{{{{ .ConfirmationURL }}}}" target="_blank" style="display:inline-block;padding:14px 28px;font-family:{SANS};font-size:14px;font-weight:600;letter-spacing:0.02em;color:#FFFFFF;text-decoration:none;border-radius:999px;">{escape(spec.cta_label)}</a>
              </td>
            </tr>
          </table>
          <p style="margin:0 0 18px;font-family:{SANS};font-size:13px;line-height:1.55;color:#6B6B6B;">{escape(spec.expiry_note)}</p>
          <table role="presentation" width="100%" cellpadding="0" cellspacing="0" border="0" style="background-color:#FAFAF8;border:1px solid #EAEAE7;border-radius:8px;">
            <tr>
              <td style="padding:12px 14px;font-family:{SANS};font-size:12px;line-height:1.5;color:#6B6B6B;">
                <span style="display:block;font-weight:600;color:#4A4A4A;margin-bottom:4px;">Direct link</span>
                <span style="word-break:break-all;color:#555555;">{{{{ .ConfirmationURL }}}}</span>
              </td>
            </tr>
          </table>"""
    elif spec.kind == "code":
        interactive_block = f"""
          <table role="presentation" width="100%" cellpadding="0" cellspacing="0" border="0" style="margin:22px 0 16px;background-color:#FAFAF8;border:1px solid #E5E5E3;border-radius:10px;">
            <tr>
              <td align="center" style="padding:20px 16px;">
                <span style="display:inline-block;font-family:ui-monospace,SFMono-Regular,Menlo,Monaco,Consolas,monospace;font-size:28px;font-weight:700;letter-spacing:0.24em;color:#181818;">{{{{ .Token }}}}</span>
              </td>
            </tr>
          </table>
          <p style="margin:0 0 10px;font-family:{SANS};font-size:13px;line-height:1.55;color:#6B6B6B;">{escape(spec.expiry_note)}</p>"""
    elif spec.kind == "notice" and spec.detail_rows:
        rows_html = "\n".join(
            f"""            <tr>
              <td style="padding:10px 14px;border-bottom:1px solid #EAEAE7;font-family:{SANS};font-size:12px;font-weight:600;letter-spacing:0.06em;text-transform:uppercase;color:#6B6B6B;width:136px;">{escape(label)}</td>
              <td style="padding:10px 14px;border-bottom:1px solid #EAEAE7;font-family:{SANS};font-size:14px;color:#181818;word-break:break-word;">{val}</td>
            </tr>"""
            for label, val in spec.detail_rows
        )
        interactive_block = f"""
          <table role="presentation" width="100%" cellpadding="0" cellspacing="0" border="0" style="margin:18px 0 8px;background-color:#FAFAF8;border:1px solid #EAEAE7;border-radius:8px;border-collapse:separate;">
{rows_html}
          </table>"""

    return f"""<!DOCTYPE html>
<html lang="en" xmlns="http://www.w3.org/1999/xhtml">
<head>
<meta charset="UTF-8">
<meta name="viewport" content="width=device-width, initial-scale=1.0">
<meta http-equiv="X-UA-Compatible" content="IE=edge">
<meta name="color-scheme" content="light">
<meta name="supported-color-schemes" content="light">
<title>{escape(spec.title)}</title>
<!--[if mso]>
<style>table,td,a,p,h1{{font-family:Georgia,Helvetica,Arial,sans-serif !important;}}</style>
<![endif]-->
</head>
<body style="margin:0;padding:0;background-color:#F6F6F4;-webkit-text-size-adjust:100%;-ms-text-size-adjust:100%;font-family:{SANS};">
<table role="presentation" width="100%" cellpadding="0" cellspacing="0" border="0" style="background-color:#F6F6F4;">
  <tr>
    <td align="center" style="padding:36px 16px;">
      <table role="presentation" width="100%" cellpadding="0" cellspacing="0" border="0" style="max-width:520px;background-color:#FFFFFF;border:1px solid #E5E5E3;border-radius:12px;">
        <tr>
          <td style="padding:36px 34px 30px;">
            <p style="margin:0;font-family:{SERIF};font-size:20px;font-weight:700;letter-spacing:0.24em;color:#181818;">KURO</p>
            <table role="presentation" cellpadding="0" cellspacing="0" border="0" style="margin:14px 0 24px;">
              <tr>
                <td width="46" height="2" style="width:46px;height:2px;background-color:#181818;font-size:0;line-height:0;">&nbsp;</td>
              </tr>
            </table>
            <p style="margin:0 0 8px;font-family:{SANS};font-size:11px;font-weight:600;letter-spacing:0.14em;text-transform:uppercase;color:#6B6B6B;">{escape(spec.kicker)}</p>
            <h1 style="margin:0 0 18px;font-family:{SERIF};font-size:26px;font-weight:400;line-height:1.24;color:#181818;">{escape(spec.heading)}</h1>
{paragraphs_html}{interactive_block}
            <p style="margin:22px 0 0;font-family:{SANS};font-size:13px;line-height:1.55;color:#6B6B6B;">{escape(spec.safety_note)}</p>
          </td>
        </tr>
        <tr>
          <td style="padding:18px 34px 24px;border-top:1px solid #EAEAE7;background-color:#FAFAF8;border-bottom-left-radius:12px;border-bottom-right-radius:12px;">
            <p style="margin:0 0 6px;font-family:{SANS};font-size:12px;line-height:1.5;color:#6B6B6B;">Kuro &middot; Aachen, Germany</p>
            <p style="margin:0;font-family:{SANS};font-size:12px;line-height:1.5;color:#6B6B6B;">
              <a href="https://kuro-legal.vercel.app/datenschutz" style="color:#4A4A4A;text-decoration:underline;">Privacy</a> &middot;
              <a href="https://kuro-legal.vercel.app/impressum" style="color:#4A4A4A;text-decoration:underline;">Legal notice</a> &middot;
              <a href="mailto:contact@lazy.space" style="color:#4A4A4A;text-decoration:underline;">contact@lazy.space</a>
            </p>
          </td>
        </tr>
      </table>
    </td>
  </tr>
</table>
</body>
</html>
"""


def main() -> None:
    OUT_DIR.mkdir(parents=True, exist_ok=True)
    for spec in TEMPLATES:
        html = render_template(spec)
        lowered = html.lower()
        assert "fonts.googleapis.com" not in lowered, f"{spec.filename} must not load Google Fonts"
        assert "anithing" not in lowered, f"{spec.filename} must not reference legacy AniThing brand"
        assert "<img" not in lowered, f"{spec.filename} must not include remote tracking images"
        assert "kuro" in lowered and "aachen, germany" in lowered, f"{spec.filename} missing Kuro branding"
        for var in spec.required_vars:
            assert var in html, f"{spec.filename} missing required variable {var}"
        out_path = OUT_DIR / spec.filename
        out_path.write_text(html, encoding="utf-8")
    print(f"Generated and self-checked {len(TEMPLATES)} Kuro email templates in {OUT_DIR}")


if __name__ == "__main__":
    main()
