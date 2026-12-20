--- Names a key the way people say it: <M-i> is Alt-i.
return function(key)
  return (key:gsub("^<M%-(.+)>$", "Alt-%1"):gsub("^<C%-(.+)>$", "Ctrl-%1"))
end
