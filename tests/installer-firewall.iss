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

procedure ExpectRefusal(Rules: Variant; Exe: String; Direction: Integer; RemoveRule: Boolean; Detail: String);
var
  Rejected: Boolean;
begin
  Rejected := False;
  try
    ChangeExistingRule(Rules, Exe, Direction, '7000-7001', RemoveRule);
  except
    Rejected := True;
  end;
  Check(Rejected, Detail);
end;

procedure TestRules;
var
  Rules, Standard, Portable, OutStandard, OutPortable, Updated: Variant;
  A, B, FirstPort, LastPort, Legacy: String;
begin
  Check(PortNumber('6980') = 6980, 'Default single port');
  Check((PortNumber('1') = 1) and (PortNumber('65535') = 65535), 'Port boundaries');
  Check((PortNumber('') = 0) and (PortNumber('0') = 0) and (PortNumber('65536') = 0)
    and (PortNumber('100000') = 0) and (PortNumber('0x10') = 0)
    and (PortNumber('1,2') = 0) and (PortNumber(' 80') = 0), 'Reject invalid ports');
  SplitPortRange('6980', FirstPort, LastPort);
  Check((FirstPort = LastPort) and (PortRange(FirstPort, LastPort) = '6980'), 'Legacy single-port switch');
  SplitPortRange('6980-6990', FirstPort, LastPort);
  Check((FirstPort = '6980') and (LastPort = '6990') and (PortRange(FirstPort, LastPort) = '6980-6990'), 'Inclusive port range');
  Check((PortRange('06980', '6980') = '6980') and (PortRange('1', '65535') = '1-65535'), 'Normalize equal ports and boundaries');
  Check((PortRange('0','6990') = '') and (PortRange('6990','6980') = '') and
    (PortRange('6980','65536') = '') and (PortRange('1','') = ''), 'Reject empty, reversed and invalid endpoints');
  SplitPortRange('6980-6990-7000', FirstPort, LastPort);
  Check(PortRange(FirstPort, LastPort) = '', 'Reject multiple separators');
  A := 'C:\Program Files\obs-studio\bin\64bit\obs64.exe';
  B := 'D:\Portable OBS\bin\64bit\obs64.exe';
  Legacy := 'VBAN Stream - OBS (' + Copy(GetSHA256OfUnicodeString(Lowercase(ExpandFileName(A))), 1, 16) + ')';
  Check(FirewallName(A, DirectionIn) = Legacy, 'Existing inbound identity preserved');
  Check(FirewallName(A, DirectionOut) = FirewallName(Uppercase(A), DirectionOut), 'Case-insensitive identity');
  Check((FirewallName(A, DirectionIn) <> FirewallName(B, DirectionIn)) and
    (FirewallName(A, DirectionOut) <> FirewallName(B, DirectionOut)) and
    (FirewallName(A, DirectionIn) <> FirewallName(A, DirectionOut)), 'Separate OBS copies and directions');

  { Detached COM objects only. No policy changes. }
  Rules := CreateOleObject('Scripting.Dictionary');
  Standard := NewFirewallRule(A, DirectionIn, '6980');
  Portable := NewFirewallRule(B, DirectionIn, '6980-6990');
  OutStandard := NewFirewallRule(A, DirectionOut, '7101-7120');
  OutPortable := NewFirewallRule(B, DirectionOut, '6999');
  Check((Standard.ApplicationName = A) and (OutStandard.ApplicationName = A) and
    (Portable.ApplicationName = B) and (OutPortable.ApplicationName = B), 'Exact programs');
  Check((Standard.LocalPorts = '6980') and (Portable.LocalPorts = '6980-6990') and
    (Portable.RemotePorts = '*'), 'Incoming rules filter local UDP ports');
  Check((OutStandard.RemotePorts = '7101-7120') and (OutPortable.RemotePorts = '6999') and
    (OutStandard.LocalPorts = '*'), 'Outgoing rules filter only destination ports');
  Check((Standard.Profiles = 2) and (Standard.RemoteAddresses = 'LocalSubnet') and
    (Standard.EdgeTraversal = False) and (OutStandard.Profiles = 2) and
    (OutStandard.RemoteAddresses = 'LocalSubnet') and (OutStandard.EdgeTraversal = False), 'Private local subnet only');
  Check((Standard.Protocol = 17) and (Standard.Direction = 1) and (Standard.Action = 1)
    and (Standard.Enabled = True), 'Enabled inbound UDP allow rule');
  Check((OutStandard.Protocol = 17) and (OutStandard.Direction = 2) and (OutStandard.Action = 1)
    and (OutStandard.Enabled = True), 'Enabled outbound UDP allow rule');
  Rules.Add(Standard.Name, Standard);
  Rules.Add(Portable.Name, Portable);
  Rules.Add(OutStandard.Name, OutStandard);
  Rules.Add(OutPortable.Name, OutPortable);
  ChangeExistingRule(Rules, A, DirectionIn, '6980-6990', False);
  ChangeExistingRule(Rules, A, DirectionIn, '6980-6990', False);
  Updated := Rules.Item(Legacy);
  Check((Rules.Count = 4) and (Updated.LocalPorts = '6980-6990') and
    (OutStandard.RemotePorts = '7101-7120'), 'Upgrade single port in place without changing outbound');
  ChangeExistingRule(Rules, A, DirectionOut, '7105', False);
  ChangeExistingRule(Rules, B, DirectionOut, '7010-7030', False);
  Check((Rules.Count = 4) and (OutStandard.RemotePorts = '7105') and
    (OutPortable.RemotePorts = '7010-7030') and (Portable.LocalPorts = '6980-6990') and
    (Updated.LocalPorts = '6980-6990'), 'Independent single and range updates');
  Portable.Grouping := 'Other';
  ExpectRefusal(Rules, B, DirectionIn, True, 'Do not remove an unrelated rule');
  Portable.Grouping := FirewallGroup;
  Portable.Profiles := 4;
  ExpectRefusal(Rules, B, DirectionIn, False, 'Do not update a modified rule');
  Portable.Profiles := 2;
  OutStandard.LocalPorts := '9999';
  ExpectRefusal(Rules, A, DirectionOut, True, 'Do not remove a source-port restricted outgoing rule');
  OutStandard.LocalPorts := '*';
  OutStandard.Direction := DirectionIn;
  ExpectRefusal(Rules, A, DirectionOut, False, 'Do not update a rule with mismatched direction');
  OutStandard.Direction := DirectionOut;
  OutStandard.RemoteAddresses := '*';
  ExpectRefusal(Rules, A, DirectionOut, True, 'Do not remove a rule with changed network scope');
  OutStandard.RemoteAddresses := 'LocalSubnet';
  ChangeExistingRule(Rules, A, DirectionIn, '', True);
  Check((Rules.Count = 3) and Rules.Exists(OutStandard.Name), 'Target only the requested direction');
  ChangeExistingRule(Rules, A, DirectionOut, '', True);
  Check((Rules.Count = 2) and Rules.Exists(Portable.Name) and Rules.Exists(OutPortable.Name),
    'Uninstall removes only the selected OBS pair');
  ChangeExistingRule(Rules, B, DirectionIn, '', True);
  ChangeExistingRule(Rules, B, DirectionOut, '', True);
  Check(Rules.Count = 0, 'Remove the portable rules independently');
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
