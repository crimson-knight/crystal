"""Tests how etc/lldb/crystal_formatters.py finds the active member of a union.

    python3 -B spec/debug/crystal_formatters_test.py

LLDB is replaced by the few objects that the lookup reads, so this needs no
debugger. ./test.sh covers whole debugger sessions.
"""

import pathlib
import sys
import types
import unittest
from unittest import mock

sys.modules['lldb'] = types.ModuleType('lldb')
sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[2] / 'etc' / 'lldb'))

import crystal_formatters  # noqa: E402

TYPE_IDS = {
    'Int32': 1,
    'Open(Int32)': 2,
    'Outer::Plain': 3,
    '/app/main.cr::Plain': 4,
    '/app/main.cr::Outer::Private': 5,
    '/app/main.cr::Box(Int32)': 6,
    '/app/two words.cr::Box(Int32)': 7,
    'Array(/app/main.cr::Pair(Int32))': 8,
    'C:\\app\\main.cr::Windows': 9,
}


class Symbol:
    def __init__(self, type_name):
        self.type_name = type_name

    def GetName(self):
        return self.type_name + ':type_id'

    def GetSymbol(self):
        return self

    def IsValid(self):
        return True

    def GetStartAddress(self):
        return self

    def GetLoadAddress(self, target):
        return TYPE_IDS[self.type_name]


class SymbolList:
    def __init__(self, symbols):
        self.symbols = symbols

    def GetSize(self):
        return len(self.symbols)

    def GetContextAtIndex(self, index):
        return self.symbols[index]


class Target:
    """The target, its process and its executable in one object."""

    def GetProcess(self):
        return self

    def GetProcessID(self):
        return 1

    def GetExecutable(self):
        return None

    def FindModule(self, executable):
        return self

    def IsValid(self):
        return True

    def GetNumSymbols(self):
        return len(TYPE_IDS)

    def GetSymbolAtIndex(self, index):
        return Symbol(list(TYPE_IDS)[index])

    def FindSymbols(self, name):
        type_name = name[:-len(':type_id')]
        return SymbolList([Symbol(type_name)] if type_name in TYPE_IDS else [])


class Member:
    def __init__(self, name):
        self.name = name

    def GetName(self):
        return self.name


class Union:
    def __init__(self, member_names):
        self.members = [Member(name) for name in member_names]

    def GetTarget(self):
        return Target()

    def GetNumChildren(self):
        return len(self.members)

    def GetChildAtIndex(self, index):
        return self.members[index]


def selected_name(member_names, type_id):
    union = Union(member_names)
    with mock.patch.multiple(
            crystal_formatters,
            union_fields=lambda value: (value, None, union, type_id),
            _read_uint32=lambda target, address: address,
            _valid_lldb_value=lambda value: True):
        return crystal_formatters.selected_union_member(None)[0]


class SelectedUnionMemberTest(unittest.TestCase):
    def test_public_types(self):
        self.assertEqual(selected_name(['Open(Int32)', 'Int32'], 2), 'Open(Int32)')
        self.assertEqual(selected_name(['Open(Int32)', 'Int32'], 1), 'Int32')

    def test_private_type_of_each_file(self):
        self.assertEqual(selected_name(['Box(Int32)', 'Int32'], 6), 'Box(Int32)')
        self.assertEqual(selected_name(['Box(Int32)', 'Int32'], 7), 'Box(Int32)')

    def test_private_type_as_a_type_argument(self):
        self.assertEqual(selected_name(['Array(Pair(Int32))', 'Int32'], 8), 'Array(Pair(Int32))')

    def test_private_type_beside_a_public_one_with_the_same_last_name(self):
        self.assertEqual(selected_name(['Plain', 'Outer::Plain'], 4), 'Plain')
        self.assertEqual(selected_name(['Plain', 'Outer::Plain'], 3), 'Outer::Plain')

    def test_type_inside_a_private_type(self):
        self.assertEqual(selected_name(['Outer::Private', 'Int32'], 5), 'Outer::Private')

    def test_windows_file_name(self):
        self.assertEqual(selected_name(['Windows', 'Int32'], 9), 'Windows')

    def test_two_members_of_one_name_give_the_raw_value(self):
        self.assertIsNone(selected_name(['Box(Int32)', 'Box(Int32)'], 6))

    def test_nil_and_unknown_ids(self):
        self.assertEqual(selected_name(['Int32'], 0), 'Nil')
        self.assertIsNone(selected_name(['Int32'], 99))


if __name__ == '__main__':
    unittest.main()
