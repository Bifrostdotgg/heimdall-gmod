-- Shows chat from Discord. A line is coloured pieces: "\1RRGGBB" and its text.
net.Receive("heimdall_chat", function()
    local parts = {}
    for colour, text in string.gmatch(net.ReadString(), "\1(%x%x%x%x%x%x)([^\1]*)") do
        parts[#parts + 1] = Color(tonumber(string.sub(colour, 1, 2), 16), tonumber(string.sub(colour, 3, 4), 16),
            tonumber(string.sub(colour, 5, 6), 16))
        parts[#parts + 1] = text
    end
    if #parts > 0 then chat.AddText(unpack(parts)) end
end)
