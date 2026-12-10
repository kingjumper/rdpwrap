// Regression tests for INI_FILE only. No wrapper DLL or service is loaded.
#include "IniFile.h"
#include <cstring>
#include <iostream>
#include <stdexcept>
#include <string>

static void Require(bool value, const char* message)
{
    if (!value) throw std::runtime_error(message);
}

static char* Mutable(const char* value) { return const_cast<char*>(value); }
static wchar_t* Mutable(const wchar_t* value) { return const_cast<wchar_t*>(value); }

class Fixture
{
public:
    wchar_t path[MAX_PATH];
    explicit Fixture(const std::string& bytes)
    {
        wchar_t directory[MAX_PATH] = {};
        DWORD length = GetTempPathW(MAX_PATH, directory);
        Require(length > 0 && length < MAX_PATH, "Cannot locate temporary directory");
        Require(GetTempFileNameW(directory, L"rpi", 0, path) != 0, "Cannot allocate temporary file");
        HANDLE file = CreateFileW(path, GENERIC_WRITE, 0, NULL, CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, NULL);
        if (file == INVALID_HANDLE_VALUE) {
            DeleteFileW(path);
            throw std::runtime_error("Cannot open temporary file");
        }
        DWORD written = 0;
        BOOL ok = WriteFile(file, bytes.data(), static_cast<DWORD>(bytes.size()), &written, NULL);
        CloseHandle(file);
        if (!ok || written != bytes.size()) {
            DeleteFileW(path);
            throw std::runtime_error("Cannot write temporary file");
        }
    }
    ~Fixture() { DeleteFileW(path); }
    Fixture(const Fixture&) = delete;
    Fixture& operator=(const Fixture&) = delete;
};

static std::string GetString(INI_FILE& ini, const char* section, const char* key)
{
    INI_VAR_STRING result = {};
    Require(ini.GetVariableInSection(Mutable(section), Mutable(key), &result), "Expected string variable missing");
    return result.Value;
}

static void ValidLines(const std::string& newline, bool trailing)
{
    std::string bytes = "; fixture" + newline + "[One]" + newline + "Name=example" + newline +
        "Enabled=1" + newline + "Number=123" + newline + "[Two]" + newline + "Last=complete";
    if (trailing) bytes += newline;
    Fixture fixture(bytes);
    INI_FILE ini(fixture.path);
    Require(ini.SectionExists(Mutable("One")), "First section missing");
    Require(ini.SectionExists(Mutable(L"Two")), "Wide section lookup failed");
    Require(GetString(ini, "One", "Name") == "example", "Incorrect first value");
    Require(GetString(ini, "Two", "Last") == "complete", "Final line lost or truncated");
    bool enabled = false;
    Require(ini.GetVariableInSection(Mutable("One"), Mutable("Enabled"), &enabled) && enabled, "Boolean lookup failed");
    INI_VAR_DWORD number = {};
    Require(ini.GetVariableInSection(Mutable("One"), Mutable("Number"), &number) && number.ValueDec == 123, "Numeric lookup failed");
    INI_SECTION_VARLIST list = {};
    Require(ini.GetSectionVariablesList(Mutable("One"), &list), "Section enumeration failed");
    const bool correctCount = list.EntriesCount == 3;
    delete[] list.NamesEntries;
    delete[] list.ValuesEntries;
    Require(correctCount, "Incorrect section variable count");
}

static void NoContent(bool missing)
{
    Fixture fixture("");
    if (missing) Require(DeleteFileW(fixture.path) != 0, "Cannot prepare missing-file fixture");
    INI_FILE ini(fixture.path);
    Require(!ini.SectionExists(Mutable("One")), "Empty/missing file produced a section");
    Require(!ini.VariableExists(Mutable(L"One"), Mutable(L"Name")), "Empty/missing file produced a variable");
}

static void Whitespace()
{
    Fixture fixture("\n \t \n; comment\n[One]\nName=\t value \t\nEmpty=\n\t \n");
    INI_FILE ini(fixture.path);
    Require(GetString(ini, "One", "Name") == "value", "Whitespace trimming failed");
    Require(GetString(ini, "One", "Empty").empty(), "Empty value changed");
}

static void ValidLimits()
{
    const std::string section(MAX_STRING_LEN - 1, 'S');
    const std::string name(MAX_STRING_LEN - 1, 'N');
    const std::string value(MAX_STRING_LEN - 1, 'V');
    Fixture fixture("[" + section + "]\n" + name + "=" + value + "\n");
    INI_FILE ini(fixture.path);
    Require(GetString(ini, section.c_str(), name.c_str()) == value, "Maximum valid field was truncated");
}

static void Rejected(const std::string& malformed)
{
    Fixture fixture("[Before]\nKey=kept\n" + malformed + "\n[After]\nKey=kept\n");
    INI_FILE ini(fixture.path);
    Require(!ini.SectionExists(Mutable("Before")), "Invalid input retained earlier sections");
    Require(!ini.SectionExists(Mutable("After")), "Invalid input retained later sections");
    const std::string truncatedSection(MAX_STRING_LEN - 1, 'S');
    Require(!ini.SectionExists(Mutable(truncatedSection.c_str())), "Oversized section was silently truncated");
}

static void ByteArrays()
{
    Fixture fixture("[Codes]\nValid=00112233445566778899AABBCCDDEEFF\nOdd=ABC\nInvalid=ABGG\nLong=" + std::string(34, '0') + "\n");
    INI_FILE ini(fixture.path);
    INI_VAR_BYTEARRAY code = {};
    Require(ini.GetVariableInSection(Mutable("Codes"), Mutable("Valid"), &code) && code.ArraySize == 16, "Maximum patch byte array rejected");
    for (int i = 0; i < 16; ++i)
        Require(static_cast<unsigned char>(code.Value[i]) == i * 0x11, "Patch byte array decoded incorrectly");
    Require(!ini.GetVariableInSection(Mutable("Codes"), Mutable("Odd"), &code), "Odd hex string accepted");
    Require(!ini.GetVariableInSection(Mutable("Codes"), Mutable("Invalid"), &code), "Non-hex characters accepted");
    Require(!ini.GetVariableInSection(Mutable("Codes"), Mutable("Long"), &code), "Oversized patch byte array silently truncated");
}

static void RealIni(const char* path)
{
    int length = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, path, -1, NULL, 0);
    Require(length > 0, "Repository INI path is not UTF-8");
    std::wstring wide(static_cast<size_t>(length), L'\0');
    Require(MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, path, -1, &wide[0], length) == length, "Cannot convert repository INI path");
    INI_FILE ini(&wide[0]);
    Require(ini.SectionExists(Mutable("PatchCodes")), "Real PatchCodes section missing");
    Require(ini.SectionExists(Mutable("10.0.19041.7940-SLInit")), "Real SLInit section missing");
    Require(GetString(ini, "10.0.19041.7940", "LocalOnlyCode.x64") == "jmpshort", "Real patch code reference changed");
    INI_VAR_DWORD offset = {};
    Require(ini.GetVariableInSection(Mutable("10.0.19041.7940"), Mutable("LocalOnlyOffset.x64"), &offset) && offset.ValueHex == 0x93051, "Real hexadecimal offset changed");
    INI_VAR_BYTEARRAY code = {};
    Require(ini.GetVariableInSection(Mutable("PatchCodes"), Mutable("jmpshort"), &code) && code.ArraySize == 1 && static_cast<unsigned char>(code.Value[0]) == 0xEB, "Real patch byte lookup failed");
}

int main(int argc, char** argv)
{
    try {
        Require(argc == 3, "Usage: ini_parser_tests <case> <repository-rdpwrap.ini>");
        const std::string name = argv[1];
        if (name == "lf") ValidLines("\n", true);
        else if (name == "crlf") ValidLines("\r\n", true);
        else if (name == "final-line") ValidLines("\n", false);
        else if (name == "empty") NoContent(false);
        else if (name == "missing") NoContent(true);
        else if (name == "whitespace") Whitespace();
        else if (name == "limits-valid") ValidLimits();
        else if (name == "long-name") Rejected(std::string(MAX_STRING_LEN, 'N') + "=value");
        else if (name == "long-value") Rejected("Name=" + std::string(MAX_STRING_LEN, 'V'));
        else if (name == "long-section") Rejected("[" + std::string(MAX_STRING_LEN, 'S') + "]");
        else if (name == "long-line") Rejected("Name=" + std::string(4096, 'V'));
        else if (name == "bytearray") ByteArrays();
        else if (name == "real-ini") RealIni(argv[2]);
        else throw std::runtime_error("Unknown test case");
        std::cout << "PASS " << name << '\n';
        return 0;
    } catch (const std::exception& error) {
        std::cerr << "FAIL " << error.what() << '\n';
        return 1;
    }
}
