[Setup]
AppName=VBAN Stream firewall checks
AppVersion=1
PrivilegesRequired=lowest
CreateAppDir=no
Uninstallable=no
OutputBaseFilename=firewall-checks

[Code]
#include "..\installer\firewall.iss"

procedure Check(Ok: Boolean; Detail: String);
begin
  if not Ok then RaiseException(Detail);
  Log('PASS: ' + Detail);
end;

procedure TestRules;
var
  Rules, Standard, Portable, Updated: Variant;
  A, B: String;
  Rejected: Boolean;
begin
  Check(ListenPort('6980') = 6980, 'Default port');
  Check((ListenPort('1') = 1) and (ListenPort('65535') = 65535), 'Port boundaries');
  Check((ListenPort('') = 0) and (ListenPort('0') = 0) and (ListenPort('65536') = 0)
    and (ListenPort('100000') = 0) and (ListenPort('0x10') = 0)
    and (ListenPort('1,2') = 0) and (ListenPort(' 80') = 0), 'Reject invalid ports');
  A := 'C:\Program Files\obs-studio\bin\64bit\obs64.exe';
  B := 'D:\Portable OBS\bin\64bit\obs64.exe';
  Check(FirewallName(A) = FirewallName(Uppercase(A)), 'Case-insensitive identity');
  Check(FirewallName(A) <> FirewallName(B), 'Separate OBS copies');

  { Use real, detached Windows rule objects. The only collection modified
    in this test is an in-memory dictionary. }
  Rules := CreateOleObject('Scripting.Dictionary');
  Standard := NewFirewallRule(A, 6980);
  Portable := NewFirewallRule(B, 6990);
  Check((Standard.ApplicationName = A) and (Standard.LocalPorts = '6980') and
    (Portable.ApplicationName = B) and (Portable.LocalPorts = '6990'), 'Exact programs and ports');
  Check((Standard.Profiles = 2) and (Standard.RemoteAddresses = 'LocalSubnet') and
    (Standard.EdgeTraversal = False), 'Private local subnet only');
  Check((Standard.Protocol = 17) and (Standard.Direction = 1) and (Standard.Action = 1)
    and (Standard.Enabled = True), 'Enabled inbound UDP allow rule');
  Rules.Add(Standard.Name, Standard);
  Rules.Add(Portable.Name, Portable);
  ChangeExistingRule(Rules, A, 7001);
  ChangeExistingRule(Rules, A, 7001);
  Updated := Rules.Item(FirewallName(A));
  Check((Rules.Count = 2) and (Updated.LocalPorts = '7001') and
    (Portable.LocalPorts = '6990'), 'Reinstall updates one port in place');
  Portable.Grouping := 'Other';
  Rejected := False;
  try
    ChangeExistingRule(Rules, B, 0);
  except
    Rejected := True;
  end;
  Check(Rejected and (Rules.Count = 2), 'Do not remove an unrelated rule');
  Portable.Grouping := FirewallGroup;
  Portable.Profiles := 4;
  Rejected := False;
  try
    ChangeExistingRule(Rules, B, 6980);
  except
    Rejected := True;
  end;
  Check(Rejected and (Portable.LocalPorts = '6990'), 'Do not update a modified rule');
  ChangeExistingRule(Rules, A, 0);
  Check((Rules.Count = 1) and Rules.Exists(FirewallName(B)), 'Remove only the selected OBS rule');
  Portable.Profiles := 2;
  ChangeExistingRule(Rules, B, 0);
  Check(Rules.Count = 0, 'Remove the portable rule independently');
end;

function InitializeSetup: Boolean;
begin
  try
    TestRules;
    Log('PASS: Firewall checks complete');
    Result := True;
  except
    Log('FAIL: ' + GetExceptionMessage);
    Result := False;
  end;
end;
