--[[
	PRM hashing: pure Lua 5.1 SHA-256 (FIPS 180-4) and the deterministic canonical encoder (AD-38 §3).
	No mutable module state. Store.H32 (FNV-1a, frozen for teamId) is unrelated and is never used here.
--]]

local _, core = ...
local CommDKP = core.CommDKP
CommDKP.PRM = CommDKP.PRM or {}
local PRM = CommDKP.PRM
PRM.Hash = PRM.Hash or {}
local Hash = PRM.Hash

local band, bxor, bnot, rshift, ror, tobit = bit.band, bit.bxor, bit.bnot, bit.rshift, bit.ror, bit.tobit
local byte, char, format, rep = string.byte, string.char, string.format, string.rep
local floor, huge = math.floor, math.huge
local concat, sort = table.concat, table.sort
local pairs, type = pairs, type

Hash.ZERO = "0000000000000000"      -- p of an author's first op / first roles op

------------------------------------------------
-- AD-38 §3.2: SHA-256
------------------------------------------------
local K = {
	0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
	0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
	0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
	0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
	0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
	0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
	0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
	0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
}
for i = 1, #K do K[i] = tobit(K[i]) end

-- Message + 0x80 + zero fill + 8-byte big-endian bit length. Valid for messages < 2^32 bytes.
local function Pad(s)
	local len = #s
	local bits = len * 8
	local hi, lo = floor(bits / 4294967296), bits % 4294967296
	return concat({
		s, "\128", rep("\0", (55 - len) % 64),
		char(0, 0, 0, hi % 256,
			floor(lo / 16777216) % 256, floor(lo / 65536) % 256, floor(lo / 256) % 256, lo % 256),
	})
end

function Hash.SHA256Hex(s)
	local msg = Pad(s)
	local h0, h1, h2, h3 = tobit(0x6a09e667), tobit(0xbb67ae85), tobit(0x3c6ef372), tobit(0xa54ff53a)
	local h4, h5, h6, h7 = tobit(0x510e527f), tobit(0x9b05688c), tobit(0x1f83d9ab), tobit(0x5be0cd19)
	local W = {}

	for offset = 1, #msg, 64 do
		for t = 0, 15 do
			local i = offset + t * 4
			local b1, b2, b3, b4 = byte(msg, i, i + 3)
			W[t] = tobit(b1 * 16777216 + b2 * 65536 + b3 * 256 + b4)
		end
		for t = 16, 63 do
			local x, y = W[t - 15], W[t - 2]
			local s0 = bxor(ror(x, 7), ror(x, 18), rshift(x, 3))
			local s1 = bxor(ror(y, 17), ror(y, 19), rshift(y, 10))
			W[t] = tobit(W[t - 16] + s0 + W[t - 7] + s1)
		end

		local a, b, c, d, e, f, g, h = h0, h1, h2, h3, h4, h5, h6, h7
		for t = 0, 63 do
			local S1 = bxor(ror(e, 6), ror(e, 11), ror(e, 25))
			local ch = bxor(band(e, f), band(bnot(e), g))
			local temp1 = tobit(h + S1 + ch + K[t + 1] + W[t])
			local S0 = bxor(ror(a, 2), ror(a, 13), ror(a, 22))
			local maj = bxor(band(a, b), band(a, c), band(b, c))
			local temp2 = tobit(S0 + maj)
			h, g, f, e = g, f, e, tobit(d + temp1)
			d, c, b, a = c, b, a, tobit(temp1 + temp2)
		end

		h0, h1, h2, h3 = tobit(h0 + a), tobit(h1 + b), tobit(h2 + c), tobit(h3 + d)
		h4, h5, h6, h7 = tobit(h4 + e), tobit(h5 + f), tobit(h6 + g), tobit(h7 + h)
	end

	-- % 2^32 maps the signed words to unsigned; bit.tohex sign handling is not relied on.
	return format("%08x%08x%08x%08x%08x%08x%08x%08x",
		h0 % 4294967296, h1 % 4294967296, h2 % 4294967296, h3 % 4294967296,
		h4 % 4294967296, h5 % 4294967296, h6 % 4294967296, h7 % 4294967296)
end

function Hash.H64(s)
	return Hash.SHA256Hex(s):sub(1, 16)
end

function Hash.H32_SHA(s)
	return Hash.SHA256Hex(s):sub(1, 8)
end

------------------------------------------------
-- AD-38 §3.3: canonical encoder (output never depends on pairs() order)
------------------------------------------------
local MAX_DEPTH = 16
local MAX_EXACT = 9007199254740992      -- 2^53

local function KeyLess(a, b)
	local ta, tb = type(a), type(b)
	if ta ~= tb then
		return ta == "number"
	end
	return a < b
end

-- Appends the encoding of v to out. Returns nil on success, otherwise the reason it cannot be encoded.
local function Encode(v, out, depth)
	local t = type(v)

	if t == "nil" then
		out[#out + 1] = "n"
	elseif t == "boolean" then
		out[#out + 1] = v and "T" or "F"
	elseif t == "number" then
		if v ~= v or v == huge or v == -huge then
			return "non-finite number"
		end
		if v == 0 then
			out[#out + 1] = "i0;"               -- -0 == 0, so both must give the same bytes
		elseif v == floor(v) and v < MAX_EXACT and v > -MAX_EXACT then
			out[#out + 1] = "i" .. format("%.0f", v) .. ";"
		else
			out[#out + 1] = "f" .. format("%.17g", v) .. ";"
		end
	elseif t == "string" then
		out[#out + 1] = "s" .. #v .. ":"
		out[#out + 1] = v
	elseif t == "table" then
		if depth > MAX_DEPTH then
			return "table nesting deeper than " .. MAX_DEPTH
		end

		local keys, count = {}, 0
		for k in pairs(v) do
			local kt = type(k)
			if kt ~= "number" and kt ~= "string" then
				return "unsupported key type " .. kt
			end
			count = count + 1
			keys[count] = k
		end

		-- count distinct integer keys that all lie in 1..count are exactly 1..count
		local isArray = count > 0
		for i = 1, count do
			local k = keys[i]
			if type(k) ~= "number" or k < 1 or k > count or k ~= floor(k) then
				isArray = false
				break
			end
		end

		if isArray then
			out[#out + 1] = "a" .. count .. ":"
			for i = 1, count do
				local why = Encode(v[i], out, depth + 1)
				if why then return why end
			end
		else
			sort(keys, KeyLess)
			out[#out + 1] = "m" .. count .. ":"
			for i = 1, count do
				local k = keys[i]
				local why = Encode(k, out, depth + 1) or Encode(v[k], out, depth + 1)
				if why then return why end
			end
		end
	else
		return "unsupported value type " .. t
	end
end

function Hash.CanonicalEncode(v)
	local out = {}
	local why = Encode(v, out, 1)
	if why then
		error("canonical: " .. why, 2)
	end
	return concat(out)
end

------------------------------------------------
-- AD-38 §3.4: known-answer tests
------------------------------------------------
local SHA_KATS = {
	{ "empty", "", "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855" },
	{ "abc", "abc", "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad" },
	{ "448-bit", "abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq",
		"248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1" },
	{ "1000 x a", rep("a", 1000), "41edece42d63e8d9bf515a9ba6932e1c20cbc9f5a5d134645adb5db1b9737ea3" },
}

local function BuildSample(reverse)
	local fields = {
		{ "b", 2 }, { "a", "x" }, { 10, true }, { 2, false }, { "1", "string key" }, { 1, "number key" },
		{ "nested", false },     -- replaced below
	}
	local result, nested = {}, {}
	local first, last, step = 1, #fields, 1
	if reverse then first, last, step = #fields, 1, -1 end
	for i = first, last, step do
		local k, v = fields[i][1], fields[i][2]
		result[k] = v
		if k ~= "nested" then nested[k] = v end
	end
	result.nested = nested
	return result
end

function Hash.RunKAT()
	for i = 1, #SHA_KATS do
		local name, input, expected = SHA_KATS[i][1], SHA_KATS[i][2], SHA_KATS[i][3]
		local got = Hash.SHA256Hex(input)
		if got ~= expected then
			return false, "SHA-256 vector '" .. name .. "' gave " .. got
		end
	end
	if Hash.H64("abc") ~= "ba7816bf8f01cfea" then
		return false, "H64 mismatch"
	end
	if Hash.H32_SHA("abc") ~= "ba7816bf" then
		return false, "H32_SHA mismatch"
	end

	local enc = Hash.CanonicalEncode
	if enc(BuildSample(false)) ~= enc(BuildSample(true)) then
		return false, "encoder depends on insertion order"
	end
	if enc({ 1, 2, 3 }) == enc({ [1] = 1, [2] = 2, [4] = 3 }) then
		return false, "encoder confuses an array with a sparse map"
	end
	if enc({ ["1"] = true }) == enc({ [1] = true }) then
		return false, "encoder confuses string and number keys"
	end

	return true, #SHA_KATS .. " SHA-256 vectors, H64/H32_SHA and encoder determinism"
end
