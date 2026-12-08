import Foundation
@testable import EarthwatchCore

enum Fixtures {
    static let sampleGEDCOM = """
    0 HEAD
    1 SOUR TEST
    1 GEDC
    2 VERS 5.5.1
    1 CHAR UTF-8
    0 @I1@ INDI
    1 NAME George /Walker/
    1 SEX M
    1 BIRT
    2 DATE 12 MAR 1850
    2 PLAC Boston, Massachusetts, USA
    3 MAP
    4 LATI N42.3601
    4 LONG W71.0589
    1 DEAT
    2 DATE 1920
    1 OCCU Blacksmith
    1 FAMS @F1@
    0 @I2@ INDI
    1 NAME Anne /Price/
    1 SEX F
    1 BIRT
    2 DATE ABT 1855
    1 DEAT Y
    1 FAMS @F1@
    1 NOTE Anne kept the family bible.
    2 CONT Second line of the note.
    0 @I3@ INDI
    1 NAME Henry /Walker/
    1 SEX M
    1 BIRT
    2 DATE 1880
    2 SOUR @S1@
    1 DEAT
    2 DATE 1950
    1 FAMC @F1@
    1 FAMS @F2@
    0 @I4@ INDI
    1 NAME Clara /Walker/
    1 SEX F
    1 BIRT
    2 DATE 1883
    1 DEAT
    2 DATE 1960
    1 FAMC @F1@
    1 FAMS @F3@
    0 @I5@ INDI
    1 NAME Paul /Walker/
    1 SEX M
    1 BIRT
    2 DATE 1910
    1 DEAT
    2 DATE 1990
    1 FAMC @F2@
    0 @I6@ INDI
    1 NAME Rose /Bell/
    1 SEX F
    1 BIRT
    2 DATE 1912
    1 DEAT
    2 DATE 1999
    1 FAMC @F3@
    0 @I7@ INDI
    1 NAME Sam /Ortiz/
    1 SEX M
    1 BIRT
    2 DATE 1915
    1 FAMC @F2@
    2 PEDI adopted
    0 @F1@ FAM
    1 HUSB @I1@
    1 WIFE @I2@
    1 MARR
    2 DATE 1878
    2 PLAC Boston
    1 CHIL @I3@
    1 CHIL @I4@
    0 @F2@ FAM
    1 HUSB @I3@
    1 CHIL @I5@
    1 CHIL @I7@
    0 @F3@ FAM
    1 WIFE @I4@
    1 CHIL @I6@
    0 @S1@ SOUR
    1 TITL Massachusetts Birth Register
    1 AUTH Commonwealth of Massachusetts
    0 TRLR
    """

    static func tree() throws -> FamilyTree {
        try GEDCOM.importTree(from: sampleGEDCOM, referenceYear: 2026).0
    }

    static func person(_ tree: FamilyTree, _ given: String) -> Person {
        tree.persons.values.first { $0.givenName == given }!
    }
}
