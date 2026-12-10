---
name: messages
description: Use to draft iMessage/SMS texts for the user, and to send one through the Messages app only after the user explicitly confirms the exact text and recipient.
---

# Messages (draft first, send only on explicit yes)

Sending a message speaks for the user to another person and cannot be undone. Default to a draft.

## Drafting
1. Work out the recipient. If the user gave a name, look it up in Contacts (a Contacts Automation prompt may appear):
   ```bash
   osascript - "Anna" <<'APPLESCRIPT'
   on run argv
     tell application "Contacts"
       set matches to every person whose name contains (item 1 of argv)
       set out to ""
       repeat with p in matches
         set out to out & name of p & " | " & (value of phones of p as text) & " | " & (value of emails of p as text) & linefeed
       end repeat
       return out
     end tell
   end run
   APPLESCRIPT
   ```
   Several matches or several numbers: ask the user which.
2. Write the message in the user's voice: short, plain, no invented facts or promises.
3. Save it to `output/message-draft.txt` and show it to the user.

## Sending (only after explicit confirmation)
- Use ask_user with the exact text, the recipient's name and handle (phone or email), and choices like "Send" / "Don't send". Send only if the answer is clearly yes for that exact text. Any edit to the text needs a new confirmation.
- Send with the text and handle passed as arguments:
  ```bash
  osascript - "+15551234567" "Running 10 minutes late" <<'APPLESCRIPT'
  on run argv
    tell application "Messages"
      set targetAccount to 1st account whose service type = iMessage
      send (item 2 of argv) to participant (item 1 of argv) of targetAccount
    end tell
  end run
  APPLESCRIPT
  ```
- Use phone numbers in international format (+country code) or the person's iMessage email.
- If that fails, check the local dictionary (`sdef /System/Applications/Messages.app | grep -iE 'participant|account|send'`); older macOS versions use `service`/`buddy` instead of `account`/`participant`. Do not guess repeatedly: report the error.
- Group chats, SMS relay and attachments are less reliable from AppleScript; offer to leave the draft for the user to send instead.
- Never send to more than one person, or more than one message, on a single confirmation unless the user approved exactly that list.

## Reading message history
- The history database (`~/Library/Messages/chat.db`) needs Full Disk Access and holds private conversations. Do not read it unless the user explicitly asks for a specific conversation and has granted access. Never export whole histories.

## Permissions
- Automation prompts appear for Messages and Contacts on first use. Error -1743 means the user declined: tell them where to allow it (System Settings → Privacy & Security → Automation) and stop.

## Outputs and report
- Drafts in `output/message-draft.txt`. In report.md say whether the message was sent (to whom, when) or left as a draft.
