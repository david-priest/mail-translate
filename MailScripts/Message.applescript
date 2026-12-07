on listchoices()
    with timeout of 3 seconds
        tell application "/System/Applications/Mail.app"
            set chosenMessages to selection
            set choices to {}
            repeat with messageIndex from 1 to (count of chosenMessages)
                set chosenMessage to item messageIndex of chosenMessages
                set end of choices to {id of chosenMessage, subject of chosenMessage, sender of chosenMessage, date sent of chosenMessage}
            end repeat
            return choices
        end tell
    end timeout
end listchoices

on readmessage(messageIndex, expectedID)
    with timeout of 3 seconds
        tell application "/System/Applications/Mail.app"
            set chosenMessages to selection
            if messageIndex < 1 or messageIndex > (count of chosenMessages) then return {}
            set chosenMessage to item messageIndex of chosenMessages
            set mailID to id of chosenMessage
            if mailID is not expectedID then return {}
            set mailSubject to subject of chosenMessage
            if mailSubject is missing value then set mailSubject to ""
            set mailSource to source of chosenMessage
            if mailSource is missing value then set mailSource to ""
            return {mailID, mailSubject, mailSource}
        end tell
    end timeout
end readmessage
