with timeout of 2 seconds
    tell application "/System/Applications/Mail.app"
        set chosenMessages to selection
        set chosenCount to count of chosenMessages
        if chosenCount is 0 then return {0, 0, 0}
        set firstID to id of first item of chosenMessages
        if chosenCount is 1 then return {1, firstID, firstID}
        return {chosenCount, firstID, id of last item of chosenMessages}
    end tell
end timeout
