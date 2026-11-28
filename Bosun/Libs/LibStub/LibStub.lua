-- LibStub 1.0.3 (public domain), bundled so embedded libraries agree on one registry.
local major, minor = "LibStub", 2
local lib = _G[major]
if lib and lib.minor and lib.minor >= minor then return lib end
lib = lib or { libs = {}, minors = {} }
lib.minor = minor
function lib:NewLibrary(name, version)
  assert(type(name) == "string" and type(version) == "number", "Bad arguments to NewLibrary")
  if self.minors[name] and self.minors[name] >= version then return nil end
  self.minors[name] = version
  self.libs[name] = self.libs[name] or {}
  return self.libs[name]
end
function lib:GetLibrary(name, silent)
  if not self.libs[name] and not silent then error("Cannot find a library instance of " .. tostring(name), 2) end
  return self.libs[name], self.minors[name]
end
setmetatable(lib, { __call = lib.GetLibrary })
_G[major] = lib
return lib
