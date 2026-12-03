#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <substrate.h>
#import <objc/runtime.h>
#import <QuartzCore/QuartzCore.h>
#import <dlfcn.h>
#import <malloc/malloc.h>
#import "engine.h"
#import "maia.h"

#define CH_ACCENT [UIColor colorWithRed:0.49 green:0.66 blue:0.32 alpha:1.0]

#define PREF_ELO     @"ChessAssist_ELO"
#define PREF_ENABLED @"ChessAssist_Enabled"
#define PREF_WINPCT  @"ChessAssist_WinPct"
#define PREF_ARROWS  @"ChessAssist_ArrowCount"
#define PREF_ALPHA   @"ChessAssist_ArrowAlpha"
#define PREF_THICK   @"ChessAssist_ArrowThick"
#define PREF_EVALCLR @"ChessAssist_ArrowEvalColor"
#define PREF_QUALITY @"ChessAssist_TrackQuality"
#define PREF_EVALLBL @"ChessAssist_EvalLabels"
#define PREF_EVALBAR @"ChessAssist_EvalBar"
#define PREF_USEMAIA @"ChessAssist_UseMaia"
#define PREF_AUTOPLAY @"ChessAssist_AutoPlay"
#define PREF_APDELAY  @"ChessAssist_AutoPlayDelay"
#define PREF_APJITEN  @"ChessAssist_AutoPlayJitterEnabled"
#define PREF_APJITRNG @"ChessAssist_AutoPlayJitterRange"
#define PREF_AP2ND    @"ChessAssist_AutoPlaySecondBest"
#define PREF_AP2NDPCT @"ChessAssist_AutoPlaySecondBestPct"
#define PREF_ASSIST_SIDE  @"ChessAssist_AssistSide"
#define PREF_ASSIST_PIECE @"ChessAssist_AssistPiece"
#define PREF_STALEMATE    @"ChessAssist_StalemateGuard"
#define DEFAULT_ELO  800

static NSInteger gElo     = DEFAULT_ELO;
static BOOL      gEnabled = YES;
static NSString *gLastFen = nil;
static NSString *gPendingFen = nil;
static BOOL      gFetching = NO;
static NSDate   *gLastFetch = nil;
static __weak id gOnlineGame = nil;
static NSDate   *gLoadTime = nil;
static NSInteger gMyColor = -1;
static NSInteger gAssistSide = 0;  // 0=Auto, 1=White, 2=Black, 3=Both
static NSInteger gAssistPiece = 0; // 0=All, 1=Pawn, 2=Knight, 3=Bishop, 4=Rook, 5=Queen, 6=King
static BOOL      gStalemateGuard = YES;
static BOOL      gDrawMode = NO;
static NSInteger gDrawColorIdx = 0;
static double    gLastEval = 0;
static BOOL      gHasEval  = NO;
static int       gForcedFlip = -1;
static BOOL      gShowWinPct = NO;
static NSInteger gArrowCount = 1;
static CGFloat   gArrowAlpha = 0.7;
static CGFloat   gArrowThick = 1.0;
static BOOL      gArrowEvalColor = YES;
static BOOL      gTrackQuality = YES;
static NSString *gQualFen = nil;
static double    gQualWhiteEval = 0;
static BOOL      gQualHave = NO;
static NSString *gLastQualDone = nil;
static double    gAccSum = 0;
static int       gAccCount = 0;
static NSString *gLastMoveQuality = nil;
static BOOL      gPuzzleCtx = NO;

enum { Q_BRILLIANT, Q_GREAT, Q_BEST, Q_EXCELLENT, Q_GOOD, Q_INACC, Q_MISS, Q_MISTAKE, Q_BLUNDER, Q_COUNT };
static int    gQ[Q_COUNT] = {0};
static double gQual2ndWhite = 0;
static BOOL   gQualHave2nd = NO;
static BOOL gShowEvalLabels = YES;
static BOOL gUseMaia = NO;
static BOOL gAutoPlay = NO;
static double gAutoPlayDelay = 0.15;
static BOOL gAutoPlayJitterEnabled = NO;
static double gAutoPlayJitterRange = 1.0;
static BOOL gAutoPlaySecondBest = NO;
static NSInteger gAutoPlaySecondBestPct = 10;
static NSString *gLastAutoPlayed = nil;
static NSMutableString *gUciSeq = nil;
static NSString *gPgnStartFen = nil;
static BOOL gShowEvalBar = YES;
static BOOL gBarHave = NO;
static double gBarWhiteEval = 0;
static BOOL gBarIsMate = NO;
static int gBarMateWhite = 0;
static BOOL gSkipNextTap = NO;

static NSMutableArray *gLog;
static NSString *gLogPath = nil;
static NSString *const gLogLock = @"CHLogLock";
static NSString *const gSwiftLock = @"CHSwiftLock";
static uint64_t gGameEpoch = 0;
static NSString *gLastEngineFEN = nil;
static NSString *gLastEncoded = nil;
static NSString *gLastOnlineKey = nil;
static NSString *gLastOnlineFEN = nil;
static NSString *gActiveFen = nil;

static void invalidatePositionCache(void) {
    gLastFen = nil;
    gLastEngineFEN = nil;
    gLastEncoded = nil;
    gLastOnlineKey = nil;
    gLastOnlineFEN = nil;
}

static void dbg(NSString *msg) {
    if (!msg) return;
    NSString *ts = [NSDateFormatter localizedStringFromDate:[NSDate date]
        dateStyle:NSDateFormatterNoStyle timeStyle:NSDateFormatterMediumStyle];
    NSString *line = [NSString stringWithFormat:@"[%@] %@", ts ?: @"", msg];
    @synchronized(gLogLock) {
        if (!gLog) gLog = [NSMutableArray array];
        [gLog addObject:line];
        while (gLog.count > 200) [gLog removeObjectAtIndex:0];

        static dispatch_once_t once;
        dispatch_once(&once, ^{
            gLogPath = [[NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES) firstObject]
                        stringByAppendingPathComponent:@"chessassist.log"];
            [@"" writeToFile:gLogPath atomically:NO encoding:NSUTF8StringEncoding error:nil];
        });
        if (gLogPath) {
            FILE *fp = fopen(gLogPath.fileSystemRepresentation, "a");
            if (fp) { fputs([line UTF8String], fp); fputc('\n', fp); fclose(fp); }
        }
    }
}

static void savePrefs(void) {
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    [d setInteger:gElo forKey:PREF_ELO];
    [d setBool:gEnabled forKey:PREF_ENABLED];
    [d setBool:gShowWinPct forKey:PREF_WINPCT];
    [d setInteger:gArrowCount forKey:PREF_ARROWS];
    [d setDouble:gArrowAlpha forKey:PREF_ALPHA];
    [d setDouble:gArrowThick forKey:PREF_THICK];
    [d setBool:gArrowEvalColor forKey:PREF_EVALCLR];
    [d setBool:gTrackQuality forKey:PREF_QUALITY];
    [d setBool:gShowEvalLabels forKey:PREF_EVALLBL];
    [d setBool:gUseMaia forKey:PREF_USEMAIA];
    [d setBool:gAutoPlay forKey:PREF_AUTOPLAY];
    [d setDouble:gAutoPlayDelay forKey:PREF_APDELAY];
    [d setBool:gShowEvalBar forKey:PREF_EVALBAR];
    [d setBool:gAutoPlayJitterEnabled forKey:PREF_APJITEN];
    [d setDouble:gAutoPlayJitterRange forKey:PREF_APJITRNG];
    [d setBool:gAutoPlaySecondBest forKey:PREF_AP2ND];
    [d setInteger:gAutoPlaySecondBestPct forKey:PREF_AP2NDPCT];
    [d setInteger:gAssistSide forKey:PREF_ASSIST_SIDE];
    [d setInteger:gAssistPiece forKey:PREF_ASSIST_PIECE];
    [d setBool:gStalemateGuard forKey:PREF_STALEMATE];
    [d synchronize];
}
static void loadPrefs(void) {
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    if ([d objectForKey:PREF_ELO]) gElo = [d integerForKey:PREF_ELO];
    if ([d objectForKey:PREF_ENABLED]) gEnabled = [d boolForKey:PREF_ENABLED];
    if ([d objectForKey:PREF_WINPCT]) gShowWinPct = [d boolForKey:PREF_WINPCT];
    if ([d objectForKey:PREF_ARROWS]) gArrowCount = [d integerForKey:PREF_ARROWS];
    if ([d objectForKey:PREF_ALPHA])  gArrowAlpha = [d doubleForKey:PREF_ALPHA];
    if ([d objectForKey:PREF_THICK])  gArrowThick = [d doubleForKey:PREF_THICK];
    if ([d objectForKey:PREF_EVALCLR]) gArrowEvalColor = [d boolForKey:PREF_EVALCLR];
    if ([d objectForKey:PREF_QUALITY]) gTrackQuality = [d boolForKey:PREF_QUALITY];
    if ([d objectForKey:PREF_EVALLBL]) gShowEvalLabels = [d boolForKey:PREF_EVALLBL];
    if ([d objectForKey:PREF_USEMAIA]) gUseMaia = [d boolForKey:PREF_USEMAIA];
    if ([d objectForKey:PREF_AUTOPLAY]) gAutoPlay = [d boolForKey:PREF_AUTOPLAY];
    if ([d objectForKey:PREF_APDELAY]) {
        gAutoPlayDelay = [d doubleForKey:PREF_APDELAY];
        if (gAutoPlayDelay < 0) gAutoPlayDelay = 0;
        if (gAutoPlayDelay > 5.0) gAutoPlayDelay = 5.0;
    }
    if ([d objectForKey:PREF_EVALBAR]) gShowEvalBar = [d boolForKey:PREF_EVALBAR];
    if ([d objectForKey:PREF_APJITEN]) gAutoPlayJitterEnabled = [d boolForKey:PREF_APJITEN];
    if ([d objectForKey:PREF_APJITRNG]) {
        gAutoPlayJitterRange = [d doubleForKey:PREF_APJITRNG];
        if (gAutoPlayJitterRange < 0) gAutoPlayJitterRange = 0;
        if (gAutoPlayJitterRange > 2.0) gAutoPlayJitterRange = 2.0;
    }
    if ([d objectForKey:PREF_AP2ND]) gAutoPlaySecondBest = [d boolForKey:PREF_AP2ND];
    if ([d objectForKey:PREF_AP2NDPCT]) {
        gAutoPlaySecondBestPct = [d integerForKey:PREF_AP2NDPCT];
    }
    if ([d objectForKey:PREF_ASSIST_SIDE]) gAssistSide = [d integerForKey:PREF_ASSIST_SIDE];
    if ([d objectForKey:PREF_ASSIST_PIECE]) gAssistPiece = [d integerForKey:PREF_ASSIST_PIECE];
    if ([d objectForKey:PREF_STALEMATE]) gStalemateGuard = [d boolForKey:PREF_STALEMATE];
    if (gAssistSide < 0 || gAssistSide > 3) gAssistSide = 0;
    if (gAssistPiece < 0 || gAssistPiece > 6) gAssistPiece = 0;
    if (gArrowAlpha < 0.3) gArrowAlpha = 0.3;
    if (gArrowAlpha > 1.0) gArrowAlpha = 1.0;
    if (gArrowThick < 0.7) gArrowThick = 0.7;
    if (gArrowThick > 1.4) gArrowThick = 1.4;
    if (gAutoPlaySecondBestPct < 0) gAutoPlaySecondBestPct = 0;
    if (gAutoPlaySecondBestPct > 50) gAutoPlaySecondBestPct = 50;
    if (gArrowCount < 1) gArrowCount = 1; if (gArrowCount > 3) gArrowCount = 3;
    int minElo = gUseMaia ? 600 : 400;
    int maxElo = gUseMaia ? 2900 : 3500;
    if (gElo < minElo) gElo = minElo;
    if (gElo > maxElo) gElo = maxElo;
}

static double evalToWinPct(double pawns, BOOL isMate, int mateIn) {
    if (isMate) return mateIn > 0 ? 100.0 : 0.0;
    double cp = pawns * 100.0;
    double w = 50.0 + 50.0 * (2.0 / (1.0 + exp(-0.00368208 * cp)) - 1.0);
    if (w < 0) w = 0; if (w > 100) w = 100;
    return w;
}

static NSInteger eloToDepth(NSInteger elo) {
    if (elo >= 3000) return 20;  if (elo >= 2600) return 18;
    if (elo >= 2400) return 16;  if (elo >= 2200) return 14;
    if (elo >= 2000) return 13;  if (elo >= 1800) return 12;
    if (elo >= 1600) return 11;  if (elo >= 1400) return 10;
    if (elo >= 1200) return 9;   if (elo >= 1000) return 8;
    if (elo >= 700)  return 6;   if (elo >= 500) return 5;
    return 4;
}

static UIImage *chSymbol(NSString *name, CGFloat ptSize, UIImageSymbolWeight weight) {
    if (!name.length) return nil;
    if (@available(iOS 13, *)) {
        UIImageSymbolConfiguration *cfg = [UIImageSymbolConfiguration configurationWithPointSize:ptSize weight:weight];
        return [UIImage systemImageNamed:name withConfiguration:cfg];
    }
    return nil;
}

static char assistPieceChar(void) {
    static const char kMap[] = {0, 'P', 'N', 'B', 'R', 'Q', 'K'};
    return (gAssistPiece >= 0 && gAssistPiece <= 6) ? kMap[gAssistPiece] : 0;
}

static NSString *assistPieceName(NSInteger idx) {
    switch (idx) {
        case 1: return @"Pawn";
        case 2: return @"Knight";
        case 3: return @"Bishop";
        case 4: return @"Rook";
        case 5: return @"Queen";
        case 6: return @"King";
        default: return @"All";
    }
}

static UIImage *chPieceVectorIcon(NSInteger pieceIdx, CGFloat size) {
    if (pieceIdx < 1 || pieceIdx > 6) return nil;
    CGSize canvas = CGSizeMake(size, size);
    UIGraphicsBeginImageContextWithOptions(canvas, NO, 0);
    CGContextRef ctx = UIGraphicsGetCurrentContext();
    if (!ctx) { UIGraphicsEndImageContext(); return nil; }
    CGFloat s = size / 24.0;
    CGContextScaleCTM(ctx, s, s);
    [[UIColor whiteColor] setFill];
    [[UIColor whiteColor] setStroke];

    UIBezierPath *p = [UIBezierPath bezierPath];
    switch (pieceIdx) {
        case 1: { // Pawn
            [p appendPath:[UIBezierPath bezierPathWithOvalInRect:CGRectMake(9.0, 3.0, 6.0, 6.0)]];
            [p moveToPoint:CGPointMake(8.0, 10.5)];
            [p addLineToPoint:CGPointMake(16.0, 10.5)];
            [p addLineToPoint:CGPointMake(14.5, 16.5)];
            [p addLineToPoint:CGPointMake(17.5, 20.5)];
            [p addLineToPoint:CGPointMake(6.5, 20.5)];
            [p addLineToPoint:CGPointMake(9.5, 16.5)];
            [p closePath];
            break;
        }
        case 2: { // Knight
            [p moveToPoint:CGPointMake(6.0, 20.5)];
            [p addLineToPoint:CGPointMake(18.0, 20.5)];
            [p addLineToPoint:CGPointMake(17.2, 16.5)];
            [p addCurveToPoint:CGPointMake(16.5, 5.5) controlPoint1:CGPointMake(19.0, 12.0) controlPoint2:CGPointMake(18.5, 8.0)];
            [p addLineToPoint:CGPointMake(14.0, 3.0)];
            [p addLineToPoint:CGPointMake(12.8, 5.2)];
            [p addLineToPoint:CGPointMake(7.0, 8.2)];
            [p addLineToPoint:CGPointMake(6.2, 11.2)];
            [p addLineToPoint:CGPointMake(8.5, 12.0)];
            [p addLineToPoint:CGPointMake(11.8, 10.5)];
            [p addCurveToPoint:CGPointMake(8.0, 17.0) controlPoint1:CGPointMake(11.5, 13.5) controlPoint2:CGPointMake(9.5, 15.0)];
            [p closePath];
            break;
        }
        case 3: { // Bishop
            [p appendPath:[UIBezierPath bezierPathWithOvalInRect:CGRectMake(10.7, 2.2, 2.6, 2.6)]];
            [p moveToPoint:CGPointMake(12.0, 5.2)];
            [p addCurveToPoint:CGPointMake(16.0, 12.5) controlPoint1:CGPointMake(15.5, 7.2) controlPoint2:CGPointMake(16.8, 10.0)];
            [p addLineToPoint:CGPointMake(14.6, 16.2)];
            [p addLineToPoint:CGPointMake(17.5, 20.5)];
            [p addLineToPoint:CGPointMake(6.5, 20.5)];
            [p addLineToPoint:CGPointMake(9.4, 16.2)];
            [p addLineToPoint:CGPointMake(8.0, 12.5)];
            [p addCurveToPoint:CGPointMake(12.0, 5.2) controlPoint1:CGPointMake(7.2, 10.0) controlPoint2:CGPointMake(8.5, 7.2)];
            [p closePath];
            break;
        }
        case 4: { // Rook
            [p moveToPoint:CGPointMake(6.5, 4.0)];
            [p addLineToPoint:CGPointMake(9.0, 4.0)];
            [p addLineToPoint:CGPointMake(9.0, 6.2)];
            [p addLineToPoint:CGPointMake(10.8, 6.2)];
            [p addLineToPoint:CGPointMake(10.8, 4.0)];
            [p addLineToPoint:CGPointMake(13.2, 4.0)];
            [p addLineToPoint:CGPointMake(13.2, 6.2)];
            [p addLineToPoint:CGPointMake(15.0, 6.2)];
            [p addLineToPoint:CGPointMake(15.0, 4.0)];
            [p addLineToPoint:CGPointMake(17.5, 4.0)];
            [p addLineToPoint:CGPointMake(17.5, 8.8)];
            [p addLineToPoint:CGPointMake(15.5, 10.2)];
            [p addLineToPoint:CGPointMake(15.5, 16.8)];
            [p addLineToPoint:CGPointMake(18.0, 20.5)];
            [p addLineToPoint:CGPointMake(6.0, 20.5)];
            [p addLineToPoint:CGPointMake(8.5, 16.8)];
            [p addLineToPoint:CGPointMake(8.5, 10.2)];
            [p addLineToPoint:CGPointMake(6.5, 8.8)];
            [p closePath];
            break;
        }
        case 5: { // Queen
            [p appendPath:[UIBezierPath bezierPathWithOvalInRect:CGRectMake(3.6, 5.8, 2.2, 2.2)]];
            [p appendPath:[UIBezierPath bezierPathWithOvalInRect:CGRectMake(7.6, 3.6, 2.2, 2.2)]];
            [p appendPath:[UIBezierPath bezierPathWithOvalInRect:CGRectMake(14.2, 3.6, 2.2, 2.2)]];
            [p appendPath:[UIBezierPath bezierPathWithOvalInRect:CGRectMake(18.2, 5.8, 2.2, 2.2)]];
            [p moveToPoint:CGPointMake(5.0, 8.5)];
            [p addLineToPoint:CGPointMake(8.6, 13.0)];
            [p addLineToPoint:CGPointMake(9.2, 6.2)];
            [p addLineToPoint:CGPointMake(12.0, 12.2)];
            [p addLineToPoint:CGPointMake(14.8, 6.2)];
            [p addLineToPoint:CGPointMake(15.4, 13.0)];
            [p addLineToPoint:CGPointMake(19.0, 8.5)];
            [p addLineToPoint:CGPointMake(17.0, 17.0)];
            [p addLineToPoint:CGPointMake(18.0, 20.5)];
            [p addLineToPoint:CGPointMake(6.0, 20.5)];
            [p addLineToPoint:CGPointMake(7.0, 17.0)];
            [p closePath];
            break;
        }
        case 6: { // King
            [p appendPath:[UIBezierPath bezierPathWithRect:CGRectMake(11.1, 2.2, 1.8, 5.0)]];
            [p appendPath:[UIBezierPath bezierPathWithRect:CGRectMake(9.5, 3.6, 5.0, 1.8)]];
            [p moveToPoint:CGPointMake(6.2, 9.2)];
            [p addCurveToPoint:CGPointMake(12.0, 8.5) controlPoint1:CGPointMake(7.5, 7.2) controlPoint2:CGPointMake(10.5, 7.2)];
            [p addCurveToPoint:CGPointMake(17.8, 9.2) controlPoint1:CGPointMake(13.5, 7.2) controlPoint2:CGPointMake(16.5, 7.2)];
            [p addCurveToPoint:CGPointMake(16.5, 16.8) controlPoint1:CGPointMake(19.5, 11.5) controlPoint2:CGPointMake(18.2, 14.8)];
            [p addLineToPoint:CGPointMake(18.0, 20.5)];
            [p addLineToPoint:CGPointMake(6.0, 20.5)];
            [p addLineToPoint:CGPointMake(7.5, 16.8)];
            [p addCurveToPoint:CGPointMake(6.2, 9.2) controlPoint1:CGPointMake(5.8, 14.8) controlPoint2:CGPointMake(4.5, 11.5)];
            [p closePath];
            break;
        }
    }
    [p fill];
    UIImage *img = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return [img imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
}

static BOOL shouldAssistSide(int side) {
    if (gAssistSide == 1) return (side == 0);
    if (gAssistSide == 2) return (side == 1);
    if (gAssistSide == 3) return YES;
    return (gMyColor < 0 || gMyColor == side);
}

static int effectiveDisplayColor(void) {
    if (gAssistSide == 1) return 0;
    if (gAssistSide == 2) return 1;
    if (gAssistSide == 3) return (gMyColor >= 0) ? (int)gMyColor : 0;
    return (gMyColor >= 0) ? (int)gMyColor : 0;
}

static void showQualityToast(NSString *text, UIColor *color, NSString *symbolName);
static void ensureMaiaLoaded(void);
static NSString *buildPGN(void);
static void updateEvalBar(void);
static void removeEvalBar(void);
static void refreshBoardOverlays(UIView *board, NSString *fen);
static void clearStalemateLayers(void);
static void setDrawModeEnabled(BOOL enabled);
static void fetchMove(NSString *fen);
static int fenSideToMove(NSString *fen);
static UIView *findBoardArea(UIView *view, int depth);
static void clampFloatingControlsToScreen(void);

static NSString *formatEvalLabel(double evalUs, BOOL isMate, int mateIn) {
    if (isMate) return [NSString stringWithFormat:@"M%d", abs(mateIn)];
    if (gShowWinPct) return [NSString stringWithFormat:@"%.0f%%", evalToWinPct(evalUs, NO, 0)];
    return [NSString stringWithFormat:@"%+.1f", evalUs];
}

static NSString *qName(int i) {
    switch (i) {
        case Q_BRILLIANT: return @"Brilliant";  case Q_GREAT:   return @"Great";
        case Q_BEST:      return @"Best";        case Q_EXCELLENT: return @"Excellent";
        case Q_GOOD:      return @"Good";        case Q_INACC:   return @"Inaccuracy";
        case Q_MISS:      return @"Miss";        case Q_MISTAKE: return @"Mistake";
        default:          return @"Blunder";
    }
}
static NSString *qIconName(int i) {
    switch (i) {
        case Q_BRILLIANT: return @"sparkles";
        case Q_GREAT:     return @"exclamationmark";
        case Q_BEST:      return @"star.fill";
        case Q_EXCELLENT: return @"checkmark";
        case Q_GOOD:      return @"hand.thumbsup.fill";
        case Q_INACC:     return @"questionmark";
        case Q_MISS:      return @"xmark";
        case Q_MISTAKE:   return @"exclamationmark.triangle.fill";
        default:          return @"xmark.octagon.fill";
    }
}
static UIColor *qColor(int i) {
    switch (i) {
        case Q_BRILLIANT: return [UIColor colorWithRed:0.0 green:0.78 blue:0.78 alpha:1];
        case Q_GREAT:     return [UIColor colorWithRed:0.30 green:0.55 blue:0.95 alpha:1];
        case Q_BEST:      return [UIColor systemGreenColor];
        case Q_EXCELLENT: return [UIColor colorWithRed:0.40 green:0.73 blue:0.42 alpha:1];
        case Q_GOOD:      return [UIColor systemTealColor];
        case Q_INACC:     return [UIColor systemYellowColor];
        case Q_MISS:      return [UIColor colorWithRed:0.95 green:0.45 blue:0.20 alpha:1];
        case Q_MISTAKE:   return [UIColor systemOrangeColor];
        default:          return [UIColor systemRedColor];
    }
}

static double moveAccuracy(double winBefore, double winAfter) {
    double wl = winBefore - winAfter; if (wl < 0) wl = 0;
    double a = 103.1668 * exp(-0.04354 * wl) - 3.1669;
    if (a < 0) a = 0; if (a > 100) a = 100;
    return a;
}

static int fenMaterial(NSString *fen, int color ) {
    NSString *place = [[fen componentsSeparatedByString:@" "] firstObject];
    int sum = 0;
    for (NSUInteger i = 0; i < place.length; i++) {
        unichar ch = [place characterAtIndex:i];
        BOOL isW = (ch >= 'A' && ch <= 'Z'), isB = (ch >= 'a' && ch <= 'z');
        if (!isW && !isB) continue;
        unichar u = isW ? ch : (unichar)(ch - 32);
        int v = (u=='P')?1 : (u=='N'||u=='B')?3 : (u=='R')?5 : (u=='Q')?9 : 0;
        if ((color == 0 && isW) || (color == 1 && isB)) sum += v;
    }
    return sum;
}

// Grade on win-% loss (chess.com-style) instead of raw centipawns — far more
// stable across shallow searches, so genuinely best moves stop showing as
// "Inaccuracy" from ±30cp eval noise.
static int classifyMove(double winLoss, BOOL playedBest, BOOL onlyGood, BOOL sacrificed) {
    if (playedBest && sacrificed) return Q_BRILLIANT;
    if (playedBest && onlyGood)   return Q_GREAT;
    if (winLoss <= 0.5)  return Q_BEST;
    if (winLoss <= 2.0)  return Q_EXCELLENT;
    if (winLoss <= 5.0)  return Q_GOOD;
    if (winLoss <= 10.0) return Q_INACC;
    if (winLoss <= 20.0) return Q_MISTAKE;
    return Q_BLUNDER;
}

static void resetAccuracy(void) {
    gGameEpoch++;
    gAccSum = 0; gAccCount = 0; gLastMoveQuality = nil;
    for (int i = 0; i < Q_COUNT; i++) gQ[i] = 0;
    gQualHave = NO; gQualHave2nd = NO; gQualFen = nil; gLastQualDone = nil;
}

static void noteUserEval(NSString *fen, double whiteEval, BOOL valid,
                         double secondWhite, BOOL have2nd) {
    gQualFen = [fen copy];
    gQualWhiteEval = whiteEval;
    gQualHave = valid;
    gQual2ndWhite = secondWhite;
    gQualHave2nd = have2nd;
}

static void analyzeUserMove(NSString *oppFen) {
    if (!gTrackQuality || !oppFen.length) return;
    if ([oppFen isEqualToString:gLastQualDone]) return;
    if (!gQualHave || !gQualFen.length) return;
    if ([oppFen isEqualToString:gQualFen]) return;
    BOOL stmWhite = ([oppFen rangeOfString:@" w "].location != NSNotFound);
    int moverColor = stmWhite ? 1 : 0;
    int userColor = (gAssistSide == 1) ? 0 :
                    (gAssistSide == 2) ? 1 :
                    (gAssistSide == 3) ? moverColor :
                    (gMyColor >= 0 ? (int)gMyColor : -1);
    if (userColor < 0) return;
    if (gAssistSide != 3 && moverColor != userColor) return;
    gLastQualDone = [oppFen copy];

    double beforeWhite = gQualWhiteEval;
    double secondWhite = gQual2ndWhite;
    BOOL   have2nd     = gQualHave2nd;
    NSString *beforeFen = [gQualFen copy];
    NSInteger depth    = MAX(14, eloToDepth(gElo)); // stable evals matter more than speed here
    uint64_t epoch     = gGameEpoch;

    EngineGo([oppFen UTF8String], (int)depth, 3500, 1,
             ^(const EngineLine *lines, int count) {
        BOOL hs   = count > 0 && lines[0].hasScore;
        BOOL mate = count > 0 && lines[0].isMate;
        int  sc   = count > 0 ? lines[0].score : 0;
        if (!hs || (mate && sc == 0)) return;
        double afterWhite = mate ? 0.0 : ((sc / 100.0) * (stmWhite ? 1 : -1));
        int mateForWhite = mate ? (stmWhite ? sc : -sc) : 0;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!gTrackQuality || epoch != gGameEpoch) return;
            double beforeUs = (userColor == 1) ? -beforeWhite : beforeWhite;
            double afterUs  = (userColor == 1) ? -afterWhite  : afterWhite;
            double secondUs = (userColor == 1) ? -secondWhite : secondWhite;
            int mateForUs   = (userColor == 1) ? -mateForWhite : mateForWhite;

            double winBefore = evalToWinPct(beforeUs, NO, 0);
            double winAfter  = mate ? (mateForUs > 0 ? 100.0 : 0.0) : evalToWinPct(afterUs, NO, 0);
            double winLoss   = winBefore - winAfter;
            if (winLoss < 0) winLoss = 0;

            BOOL playedBest = winLoss <= 0.5;
            BOOL onlyGood   = have2nd && (beforeUs - secondUs) >= 1.5;

            int dBefore = fenMaterial(beforeFen, userColor) - fenMaterial(beforeFen, 1 - userColor);
            int dAfter  = fenMaterial(oppFen,    userColor) - fenMaterial(oppFen,    1 - userColor);
            BOOL sacrificed = (dAfter <= -2) && (dAfter < dBefore);

            int cat = classifyMove(winLoss, playedBest, onlyGood, sacrificed);
            gQ[cat]++;
            double acc = moveAccuracy(winBefore, winAfter);
            gAccSum += acc; gAccCount++;
            gLastMoveQuality = [NSString stringWithFormat:@"%@ (-%.1f%%)", qName(cat), winLoss];
            showQualityToast(qName(cat), qColor(cat), qIconName(cat));
        });
    });
}

static char gBoard[64];
static int  gSide;
static int  gCastle;
static int  gEp;
static int  gHalf;
static int  gFull;

static void parseFEN(NSString *fen) {
    memset(gBoard, ' ', 64);
    gSide = 0; gCastle = 0; gEp = -1; gHalf = 0; gFull = 1;
    if (!fen.length) fen = @"rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1";
    NSArray *parts = [fen componentsSeparatedByString:@" "];
    NSString *placement = parts[0];
    int sq = 56;
    for (NSUInteger i = 0; i < placement.length; i++) {
        unichar c = [placement characterAtIndex:i];
        if (c == '/') { sq -= 16; }
        else if (c >= '1' && c <= '8') { sq += (c - '0'); }
        else { if (sq >= 0 && sq < 64) gBoard[sq] = (char)c; sq++; }
    }
    if (parts.count > 1) gSide = [[parts[1] lowercaseString] isEqualToString:@"b"] ? 1 : 0;
    if (parts.count > 2) {
        NSString *cas = parts[2];
        if ([cas containsString:@"K"]) gCastle |= 1;
        if ([cas containsString:@"Q"]) gCastle |= 2;
        if ([cas containsString:@"k"]) gCastle |= 4;
        if ([cas containsString:@"q"]) gCastle |= 8;
    }
    if (parts.count > 3 && ![parts[3] isEqualToString:@"-"]) {
        NSString *ep = parts[3];
        if (ep.length >= 2) {
            int file = [ep characterAtIndex:0] - 'a';
            int rank = [ep characterAtIndex:1] - '1';
            if (file >= 0 && file < 8 && rank >= 0 && rank < 8) gEp = rank * 8 + file;
        }
    }
    if (parts.count > 4) gHalf = [parts[4] intValue];
    if (parts.count > 5) gFull = [parts[5] intValue];
}

static void applyMove(int from, int to, char promo) {
    if (from < 0 || from > 63 || to < 0 || to > 63) return;
    char piece = gBoard[from];
    char captured = gBoard[to];
    gBoard[from] = ' ';
    if ((piece == 'P' || piece == 'p') && to == gEp) {
        int capSq = (piece == 'P') ? to - 8 : to + 8;
        if (capSq >= 0 && capSq < 64) gBoard[capSq] = ' ';
    }
    if (piece == 'K' && from == 4) {
        if (to == 6) { gBoard[5] = gBoard[7]; gBoard[7] = ' '; }
        else if (to == 2) { gBoard[3] = gBoard[0]; gBoard[0] = ' '; }
    }
    if (piece == 'k' && from == 60) {
        if (to == 62) { gBoard[61] = gBoard[63]; gBoard[63] = ' '; }
        else if (to == 58) { gBoard[59] = gBoard[56]; gBoard[56] = ' '; }
    }
    if (promo) gBoard[to] = (gSide == 0) ? (char)toupper(promo) : (char)tolower(promo);
    else gBoard[to] = piece;
    gEp = -1;
    if (piece == 'P' && (to - from) == 16) gEp = from + 8;
    if (piece == 'p' && (from - to) == 16) gEp = from - 8;
    if (piece == 'K') gCastle &= ~3;
    if (piece == 'k') gCastle &= ~12;
    if (from == 0 || to == 0) gCastle &= ~2;
    if (from == 7 || to == 7) gCastle &= ~1;
    if (from == 56 || to == 56) gCastle &= ~8;
    if (from == 63 || to == 63) gCastle &= ~4;
    if (piece == 'P' || piece == 'p' || captured != ' ') gHalf = 0; else gHalf++;
    if (gSide == 1) gFull++;
    gSide = 1 - gSide;
}

static NSString *generateFEN(void) {
    NSMutableString *fen = [NSMutableString string];
    for (int rank = 7; rank >= 0; rank--) {
        int empty = 0;
        for (int file = 0; file < 8; file++) {
            char p = gBoard[rank * 8 + file];
            if (p == ' ') { empty++; }
            else {
                if (empty) { [fen appendFormat:@"%d", empty]; empty = 0; }
                [fen appendFormat:@"%c", p];
            }
        }
        if (empty) [fen appendFormat:@"%d", empty];
        if (rank > 0) [fen appendString:@"/"];
    }
    [fen appendFormat:@" %c ", gSide == 0 ? 'w' : 'b'];
    NSMutableString *cas = [NSMutableString string];
    if (gCastle & 1) [cas appendString:@"K"];
    if (gCastle & 2) [cas appendString:@"Q"];
    if (gCastle & 4) [cas appendString:@"k"];
    if (gCastle & 8) [cas appendString:@"q"];
    [fen appendString:cas.length ? cas : @"-"];
    if (gEp >= 0) [fen appendFormat:@" %c%c", 'a'+(gEp%8), '1'+(gEp/8)];
    else [fen appendString:@" -"];
    [fen appendFormat:@" %d %d", gHalf, gFull];
    return fen;
}

static NSString *TCN_TABLE = @"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789!?{~}(^)[_]@#$,./`-*+=";

static int tcnIndex(unichar c) {
    NSUInteger idx = [TCN_TABLE rangeOfString:[NSString stringWithCharacters:&c length:1]].location;
    return (idx == NSNotFound) ? -1 : (int)idx;
}

static NSString *decodeTCNToFEN(NSString *initialFEN, NSString *encoded) {
    parseFEN(initialFEN);
    gPgnStartFen = [initialFEN copy];
    if (!gUciSeq) gUciSeq = [NSMutableString string];
    [gUciSeq setString:@""];
    if (!encoded.length) return generateFEN();
    for (NSUInteger i = 0; i + 1 < encoded.length; i += 2) {
        int fromIdx = tcnIndex([encoded characterAtIndex:i]);
        int toIdx   = tcnIndex([encoded characterAtIndex:i + 1]);
        if (fromIdx < 0 || fromIdx > 63 || toIdx < 0) continue;
        int from = fromIdx, to;
        char promo = 0;
        if (toIdx <= 63) {
            to = toIdx;
        } else {
            int offset = toIdx - 64;
            int pieceIdx = offset / 3;
            int dir = offset % 3;
            static const char promoChars[] = "qnrb";
            if (pieceIdx < 0 || pieceIdx >= 4) continue;
            promo = promoChars[pieceIdx];
            int fromFile = from % 8;
            int toFile = fromFile + dir - 1;
            if (toFile < 0 || toFile > 7) continue;
            to = (from >= 48) ? (56 + toFile) : (0 + toFile);
        }
        applyMove(from, to, promo);
        char u[6] = { (char)('a' + from % 8), (char)('1' + from / 8),
                      (char)('a' + to % 8),   (char)('1' + to / 8),
                      (char)(promo ? tolower((unsigned char)promo) : 0), 0 };
        [gUciSeq appendFormat:@"%s ", u];
    }
    return generateFEN();
}

static NSMutableArray<CALayer *> *gArrowLayers = nil;
static __weak UIView *gBoardView = nil;
static __weak UIView *gBotBoard  = nil;
static __weak UIView *gPuzzleBoard = nil;
static __weak UIView *gDrawBoard = nil;
static __weak UIView *gOnlineDrawBoard = nil;
static NSDate *gBotSeen    = nil;
static NSDate *gOnlineSeen = nil;
static NSArray *gCurrentArrows = nil;
static BOOL    gArrowFlipped = NO;
static CGRect  gArrowBounds = CGRectZero;
static __weak UIView *gArrowBoard = nil;

static CGPoint squareToPoint(int sq, CGRect bounds, BOOL flipped) {
    int file = sq % 8;
    int rank = sq / 8;
    CGFloat sqW = bounds.size.width / 8.0;
    CGFloat sqH = bounds.size.height / 8.0;
    CGFloat x, y;
    if (flipped) {
        x = (7 - file) * sqW + sqW / 2.0;
        y = rank * sqH + sqH / 2.0;
    } else {
        x = file * sqW + sqW / 2.0;
        y = (7 - rank) * sqH + sqH / 2.0;
    }
    return CGPointMake(x, y);
}

static BOOL parseMoveUCI(NSString *move, int *fromSq, int *toSq) {
    if (move.length < 4) return NO;
    int ff = [move characterAtIndex:0] - 'a';
    int fr = [move characterAtIndex:1] - '1';
    int tf = [move characterAtIndex:2] - 'a';
    int tr = [move characterAtIndex:3] - '1';
    if (ff < 0 || ff > 7 || fr < 0 || fr > 7 || tf < 0 || tf > 7 || tr < 0 || tr > 7) return NO;
    *fromSq = fr * 8 + ff;
    *toSq   = tr * 8 + tf;
    return YES;
}

static UIBezierPath *arrowPath(CGPoint from, CGPoint to, CGFloat headLen, CGFloat headW, CGFloat shaftW) {
    CGFloat dx = to.x - from.x, dy = to.y - from.y;
    CGFloat len = sqrtf(dx * dx + dy * dy);
    if (len < 1) return nil;

    CGFloat ux = dx / len, uy = dy / len;
    CGFloat px = -uy,      py = ux;

    CGPoint shaftL1 = { from.x + px * shaftW / 2, from.y + py * shaftW / 2 };
    CGPoint shaftR1 = { from.x - px * shaftW / 2, from.y - py * shaftW / 2 };
    CGPoint neckL   = { to.x - ux * headLen + px * shaftW / 2, to.y - uy * headLen + py * shaftW / 2 };
    CGPoint neckR   = { to.x - ux * headLen - px * shaftW / 2, to.y - uy * headLen - py * shaftW / 2 };
    CGPoint wingL   = { to.x - ux * headLen + px * headW / 2,  to.y - uy * headLen + py * headW / 2 };
    CGPoint wingR   = { to.x - ux * headLen - px * headW / 2,  to.y - uy * headLen - py * headW / 2 };

    UIBezierPath *path = [UIBezierPath bezierPath];
    [path moveToPoint:shaftL1];
    [path addLineToPoint:neckL];
    [path addLineToPoint:wingL];
    [path addLineToPoint:to];
    [path addLineToPoint:wingR];
    [path addLineToPoint:neckR];
    [path addLineToPoint:shaftR1];
    [path closePath];
    return path;
}

static UIBezierPath *buildMoveArrowPath(int fromSq, int toSq, CGRect bounds, BOOL flipped,
                                        CGFloat headLen, CGFloat headW, CGFloat shaftW) {
    if (fromSq < 0 || fromSq > 63 || toSq < 0 || toSq > 63 || fromSq == toSq) return nil;
    CGPoint from = squareToPoint(fromSq, bounds, flipped);
    CGPoint to   = squareToPoint(toSq,   bounds, flipped);

    int ff = fromSq % 8, fr = fromSq / 8;
    int tf = toSq % 8,   tr = toSq / 8;
    int df = tf - ff,    dr = tr - fr;
    if ((abs(df) == 1 && abs(dr) == 2) || (abs(df) == 2 && abs(dr) == 1)) {
        int cornerSq = (abs(dr) == 2) ? (tr * 8 + ff) : (fr * 8 + tf);
        CGPoint corner = squareToPoint(cornerSq, bounds, flipped);

        CGFloat dx1 = corner.x - from.x, dy1 = corner.y - from.y;
        CGFloat len1 = sqrtf(dx1 * dx1 + dy1 * dy1);
        CGFloat dx2 = to.x - corner.x, dy2 = to.y - corner.y;
        CGFloat len2 = sqrtf(dx2 * dx2 + dy2 * dy2);
        if (len1 >= 1 && len2 >= 1) {
            CGFloat ux1 = dx1 / len1, uy1 = dy1 / len1;
            CGFloat ux2 = dx2 / len2, uy2 = dy2 / len2;
            CGFloat px1 = -uy1, py1 = ux1;
            CGFloat px2 = -uy2, py2 = ux2;
            CGFloat cross = ux1 * uy2 - uy1 * ux2;
            CGFloat hs = shaftW * 0.5;
            CGFloat hw = headW * 0.5;

            CGPoint neckCenter = CGPointMake(to.x - ux2 * headLen, to.y - uy2 * headLen);
            CGPoint wingL = CGPointMake(neckCenter.x + px2 * hw, neckCenter.y + py2 * hw);
            CGPoint wingR = CGPointMake(neckCenter.x - px2 * hw, neckCenter.y - py2 * hw);
            CGPoint neckL = CGPointMake(neckCenter.x + px2 * hs, neckCenter.y + py2 * hs);
            CGPoint neckR = CGPointMake(neckCenter.x - px2 * hs, neckCenter.y - py2 * hs);

            CGPoint startL = CGPointMake(from.x + px1 * hs, from.y + py1 * hs);
            CGPoint startR = CGPointMake(from.x - px1 * hs, from.y - py1 * hs);

            CGPoint elbowOut, elbowIn;
            if (cross > 0) {
                // Turning left (CCW in screen coords) -> outer corner is (-px1, -py1) / (-px2, -py2)
                elbowIn  = CGPointMake(corner.x + px1 * hs + px2 * hs, corner.y + py1 * hs + py2 * hs);
                elbowOut = CGPointMake(corner.x - px1 * hs - px2 * hs, corner.y - py1 * hs - py2 * hs);
            } else {
                elbowIn  = CGPointMake(corner.x - px1 * hs - px2 * hs, corner.y - py1 * hs - py2 * hs);
                elbowOut = CGPointMake(corner.x + px1 * hs + px2 * hs, corner.y + py1 * hs + py2 * hs);
            }

            UIBezierPath *path = [UIBezierPath bezierPath];
            if (cross > 0) {
                [path moveToPoint:startL];
                [path addLineToPoint:elbowIn];
                [path addLineToPoint:neckL];
                [path addLineToPoint:wingL];
                [path addLineToPoint:to];
                [path addLineToPoint:wingR];
                [path addLineToPoint:neckR];
                [path addLineToPoint:elbowOut];
                [path addLineToPoint:startR];
            } else {
                [path moveToPoint:startL];
                [path addLineToPoint:elbowOut];
                [path addLineToPoint:neckL];
                [path addLineToPoint:wingL];
                [path addLineToPoint:to];
                [path addLineToPoint:wingR];
                [path addLineToPoint:neckR];
                [path addLineToPoint:elbowIn];
                [path addLineToPoint:startR];
            }
            [path closePath];
            return path;
        }
    }
    return arrowPath(from, to, headLen, headW, shaftW);
}

static void clearArrow(void) {
    if (gArrowLayers) {
        for (CALayer *l in gArrowLayers) [l removeFromSuperlayer];
        [gArrowLayers removeAllObjects];
    }
    gCurrentArrows = nil;
    gArrowBounds = CGRectZero;
    gArrowBoard = nil;
}

static CAShapeLayer *buildArrowLayer(NSString *moveUCI, CGRect bounds, BOOL flipped,
                                     double evalForUs, int rank) {
    int fromSq = 0, toSq = 0;
    if (!parseMoveUCI(moveUCI, &fromSq, &toSq)) return nil;
    if (bounds.size.width < 8) return nil;

    CGFloat sqSize = bounds.size.width / 8.0;
    CGFloat t = gArrowThick;
    UIBezierPath *path = buildMoveArrowPath(fromSq, toSq, bounds, flipped,
                                            sqSize * 0.45, sqSize * 0.65 * t, sqSize * 0.25 * t);
    if (!path) return nil;

    CGFloat a = gArrowAlpha;
    UIColor *fillColor, *strokeColor;
    if (rank > 0) {

        CGFloat sa = a * 0.55;
        fillColor   = [UIColor colorWithRed:0.55 green:0.55 blue:0.6 alpha:sa];
        strokeColor = [UIColor colorWithRed:0.35 green:0.35 blue:0.4 alpha:MIN(1.0, sa + 0.2)];
    } else if (!gArrowEvalColor) {
        fillColor   = [UIColor colorWithRed:0.2 green:0.8 blue:0.2 alpha:a];
        strokeColor = [UIColor colorWithRed:0.1 green:0.5 blue:0.1 alpha:MIN(1.0, a + 0.2)];
    } else if (evalForUs > 1.0) {
        fillColor   = [UIColor colorWithRed:0.2 green:0.8 blue:0.2 alpha:a];
        strokeColor = [UIColor colorWithRed:0.1 green:0.5 blue:0.1 alpha:MIN(1.0, a + 0.2)];
    } else if (evalForUs < -1.0) {
        fillColor   = [UIColor colorWithRed:0.9 green:0.2 blue:0.2 alpha:a];
        strokeColor = [UIColor colorWithRed:0.6 green:0.1 blue:0.1 alpha:MIN(1.0, a + 0.2)];
    } else {
        fillColor   = [UIColor colorWithRed:0.95 green:0.75 blue:0.1 alpha:a];
        strokeColor = [UIColor colorWithRed:0.7  green:0.55 blue:0.0 alpha:MIN(1.0, a + 0.2)];
    }

    CAShapeLayer *layer = [CAShapeLayer layer];
    layer.path = path.CGPath;
    layer.fillColor = fillColor.CGColor;
    layer.strokeColor = strokeColor.CGColor;
    layer.lineWidth = 1.5;
    layer.zPosition = 9999 - rank;
    return layer;
}

static void drawArrowsCore(UIView *board, BOOL flipped) {
    if (!board || !board.window || !gCurrentArrows.count) return;
    CGRect bounds = board.bounds;
    if (bounds.size.width < 8 || bounds.size.height < 8) return;
    CGFloat sqSize = bounds.size.width / 8.0;
    if (!gArrowLayers) gArrowLayers = [NSMutableArray array];
    for (CALayer *l in gArrowLayers) [l removeFromSuperlayer];
    [gArrowLayers removeAllObjects];

    gArrowFlipped = flipped;
    gArrowBounds = bounds;
    gArrowBoard = board;

    for (NSDictionary *a in gCurrentArrows) {
        CAShapeLayer *layer = buildArrowLayer(a[@"move"], bounds, flipped,
                                              [a[@"eval"] doubleValue], [a[@"rank"] intValue]);
        if (layer) { [board.layer addSublayer:layer]; [gArrowLayers addObject:layer]; }

        NSString *label = a[@"label"];
        if (a[@"rawEvalUs"] && ![a[@"isPolicy"] boolValue]) {
            label = formatEvalLabel([a[@"rawEvalUs"] doubleValue],
                                    [a[@"isMate"] boolValue],
                                    [a[@"mateIn"] intValue]);
        }
        int fromSq = 0, toSq = 0;
        if (gShowEvalLabels && label.length && parseMoveUCI(a[@"move"], &fromSq, &toSq)) {
            CGPoint toPt = squareToPoint(toSq, bounds, flipped);
            CATextLayer *tl = [CATextLayer layer];
            tl.string = label;
            tl.fontSize = MAX(8.0, sqSize * 0.30);
            tl.alignmentMode = kCAAlignmentCenter;
            tl.foregroundColor = [UIColor whiteColor].CGColor;
            tl.backgroundColor = [[UIColor blackColor] colorWithAlphaComponent:0.6].CGColor;
            tl.cornerRadius = 3; tl.masksToBounds = YES;
            tl.contentsScale = [UIScreen mainScreen].scale;
            CGFloat lw = sqSize * 0.7, lh = sqSize * 0.36;
            tl.frame = CGRectMake(toPt.x - lw / 2, toPt.y - lh / 2, lw, lh);
            tl.zPosition = 10001;
            [board.layer addSublayer:tl]; [gArrowLayers addObject:tl];
        }
    }
}

static void reassertArrow(UIView *board);
static BOOL isBoardOnScreen(UIView *v);
static BOOL detectBoardFlipped(UIView *board);

static void drawArrowsOnBoard(NSArray *arrows, UIView *board, BOOL flipped) {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!gEnabled) return;
        clearArrow();
        gCurrentArrows = [arrows copy];
        gArrowFlipped = flipped;
        drawArrowsCore(board, flipped);
        if (gArrowLayers.count)
            dbg([NSString stringWithFormat:@"arrows: %lu", (unsigned long)gArrowLayers.count]);

        for (double delay = 0.4; delay <= 2.0; delay += 0.5) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{ reassertArrow(board); });
        }
    });
}

static void reassertArrow(UIView *board) {
    if (!gEnabled || !gCurrentArrows.count || !board || !board.window) return;
    BOOL curFlipped = detectBoardFlipped(board);
    CALayer *first = gArrowLayers.firstObject;
    if (first && first.superlayer == board.layer &&
        gArrowBoard == board &&
        curFlipped == gArrowFlipped &&
        CGRectEqualToRect(gArrowBounds, board.bounds)) {
        return;
    }
    drawArrowsCore(board, curFlipped);
}

static void showSettingsMenu(void);
static void updateFloatBtn(NSString *text);

@interface CHAssistBtnHandler : NSObject
+ (void)floatBtnTapped;
+ (void)handlePan:(UIPanGestureRecognizer *)pan;
+ (void)handleLongPress:(UILongPressGestureRecognizer *)lp;
@end

@implementation CHAssistBtnHandler
+ (void)floatBtnTapped {
    if (gSkipNextTap) { gSkipNextTap = NO; return; }
    showSettingsMenu();
}
+ (void)handlePan:(UIPanGestureRecognizer *)pan {
    UIView *btn = pan.view;
    UIView *container = btn.superview;
    if (!btn || !container) return;
    CGPoint translation = [pan translationInView:container];
    CGFloat hw = btn.bounds.size.width * 0.5;
    CGFloat hh = btn.bounds.size.height * 0.5;
    CGFloat minX = hw + 4.0, maxX = MAX(minX, container.bounds.size.width - hw - 4.0);
    CGFloat minY = hh + 20.0, maxY = MAX(minY, container.bounds.size.height - hh - 20.0);
    CGFloat nx = MIN(maxX, MAX(minX, btn.center.x + translation.x));
    CGFloat ny = MIN(maxY, MAX(minY, btn.center.y + translation.y));
    btn.center = CGPointMake(nx, ny);
    [pan setTranslation:CGPointZero inView:container];
}
+ (void)handleLongPress:(UILongPressGestureRecognizer *)lp {
    if (lp.state != UIGestureRecognizerStateBegan) return;
    gSkipNextTap = YES;
    gEnabled = !gEnabled;
    savePrefs();
    if (!gEnabled) {
        clearArrow();
        removeEvalBar();
        updateFloatBtn(nil);
        refreshBoardOverlays(gDrawBoard ?: gBoardView, gActiveFen);
    } else {
        clearStalemateLayers();
        invalidatePositionCache();
    }
    dbg([NSString stringWithFormat:@"quick toggle: %@", gEnabled ? @"ON" : @"OFF"]);
    showQualityToast(gEnabled ? @"Assistant On" : @"Assistant Paused",
                     gEnabled ? CH_ACCENT : [UIColor systemRedColor],
                     gEnabled ? @"play.fill" : @"pause.fill");
}
@end

static UIWindow *gBtnWin = nil;
static UIButton *gFloatBtn = nil;
static UIWindow *gMenuWin = nil;
static UIWindow *gDrawToolbarWin = nil;
static UIView   *gDrawToolbarView = nil;

static UIWindow *findAppMainWindow(void) {
    if (@available(iOS 13, *)) {
        for (UIScene *sc in [UIApplication sharedApplication].connectedScenes) {
            if (![sc isKindOfClass:[UIWindowScene class]]) continue;
            if (sc.activationState != UISceneActivationStateForegroundActive) continue;
            UIWindowScene *ws = (UIWindowScene *)sc;
            for (UIWindow *w in ws.windows) {
                if (w == gBtnWin || w == gMenuWin || w == gDrawToolbarWin || w.hidden) continue;
                return w;
            }
        }
    }
    UIWindow *dw = [UIApplication sharedApplication].delegate.window;
    if (dw && dw != gBtnWin && dw != gMenuWin && dw != gDrawToolbarWin) return dw;
    for (UIWindow *w in [UIApplication sharedApplication].windows) {
        if (w != gBtnWin && w != gMenuWin && w != gDrawToolbarWin && !w.hidden) return w;
    }
    return nil;
}

static void setupFloatingButton(void) {
    if (gBtnWin) return;

    UIWindowScene *activeScene = nil;
    if (@available(iOS 13, *)) {
        for (UIScene *sc in [UIApplication sharedApplication].connectedScenes) {
            if (sc.activationState == UISceneActivationStateForegroundActive &&
                [sc isKindOfClass:[UIWindowScene class]]) {
                activeScene = (UIWindowScene *)sc;
                break;
            }
        }
        if (!activeScene && !findAppMainWindow()) return;
    }

    if (@available(iOS 13, *)) {
        if (activeScene) gBtnWin = [[UIWindow alloc] initWithWindowScene:activeScene];
    }
    if (!gBtnWin) gBtnWin = [[UIWindow alloc] initWithFrame:[UIScreen mainScreen].bounds];

    gBtnWin.windowLevel = UIWindowLevelAlert + 2;
    gBtnWin.backgroundColor = [UIColor clearColor];
    gBtnWin.userInteractionEnabled = YES;
    gBtnWin.rootViewController = [[UIViewController alloc] init];
    gBtnWin.rootViewController.view.backgroundColor = [UIColor clearColor];
    gBtnWin.rootViewController.view.userInteractionEnabled = YES;

    CGFloat btnSize = 40;
    CGFloat screenW = gBtnWin.bounds.size.width > 0 ? gBtnWin.bounds.size.width : [UIScreen mainScreen].bounds.size.width;
    CGFloat screenH = gBtnWin.bounds.size.height > 0 ? gBtnWin.bounds.size.height : [UIScreen mainScreen].bounds.size.height;
    CGFloat x = screenW - btnSize - 8;
    CGFloat y = screenH * 0.45;

    gFloatBtn = [UIButton buttonWithType:UIButtonTypeCustom];
    gFloatBtn.frame = CGRectMake(x, y, btnSize, 32);
    gFloatBtn.backgroundColor = [UIColor colorWithRed:0.15 green:0.15 blue:0.15 alpha:0.85];
    gFloatBtn.tintColor = [UIColor whiteColor];
    gFloatBtn.layer.cornerRadius = 8;
    gFloatBtn.layer.borderColor = [UIColor colorWithWhite:0.4 alpha:1].CGColor;
    gFloatBtn.layer.borderWidth = 1;
    [gFloatBtn addTarget:[CHAssistBtnHandler class] action:@selector(floatBtnTapped) forControlEvents:UIControlEventTouchUpInside];

    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:[CHAssistBtnHandler class] action:@selector(handlePan:)];
    [gFloatBtn addGestureRecognizer:pan];

    UILongPressGestureRecognizer *lp = [[UILongPressGestureRecognizer alloc]
        initWithTarget:[CHAssistBtnHandler class] action:@selector(handleLongPress:)];
    lp.minimumPressDuration = 0.45;
    [gFloatBtn addGestureRecognizer:lp];

    [gBtnWin.rootViewController.view addSubview:gFloatBtn];
    gBtnWin.hidden = NO;
    updateFloatBtn(nil);
}

static void clampFloatingControlsToScreen(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        CGRect sb = [UIScreen mainScreen].bounds;
        if (gBtnWin) {
            if (!CGRectEqualToRect(gBtnWin.frame, sb)) gBtnWin.frame = sb;
            if (gFloatBtn && gFloatBtn.superview) {
                CGRect cb = gFloatBtn.superview.bounds;
                CGFloat hw = gFloatBtn.bounds.size.width * 0.5;
                CGFloat hh = gFloatBtn.bounds.size.height * 0.5;
                CGFloat nx = MIN(MAX(hw + 4.0, gFloatBtn.center.x), MAX(hw + 4.0, cb.size.width - hw - 4.0));
                CGFloat ny = MIN(MAX(hh + 20.0, gFloatBtn.center.y), MAX(hh + 20.0, cb.size.height - hh - 20.0));
                gFloatBtn.center = CGPointMake(nx, ny);
            }
        }
        if (gDrawToolbarWin) {
            if (!CGRectEqualToRect(gDrawToolbarWin.frame, sb)) gDrawToolbarWin.frame = sb;
            if (gDrawToolbarView && gDrawToolbarView.superview) {
                CGRect cb = gDrawToolbarView.superview.bounds;
                CGFloat hw = gDrawToolbarView.bounds.size.width * 0.5;
                CGFloat hh = gDrawToolbarView.bounds.size.height * 0.5;
                CGFloat nx = MIN(MAX(hw + 8.0, gDrawToolbarView.center.x), MAX(hw + 8.0, cb.size.width - hw - 8.0));
                CGFloat ny = MIN(MAX(hh + 24.0, gDrawToolbarView.center.y), MAX(hh + 24.0, cb.size.height - hh - 24.0));
                gDrawToolbarView.center = CGPointMake(nx, ny);
            }
        }
    });
}

%hook UIWindow
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    if (self == gBtnWin) {
        if (!gFloatBtn || gBtnWin.hidden) return nil;
        CGPoint btnPoint = [gFloatBtn convertPoint:point fromView:self];
        if ([gFloatBtn pointInside:btnPoint withEvent:event]) {
            return gFloatBtn;
        }
        return nil;
    }
    if (self == gDrawToolbarWin) {
        if (!gDrawToolbarView || gDrawToolbarWin.hidden) return nil;
        CGPoint tbPoint = [gDrawToolbarView convertPoint:point fromView:self];
        if ([gDrawToolbarView pointInside:tbPoint withEvent:event]) {
            return [gDrawToolbarView hitTest:tbPoint withEvent:event] ?: gDrawToolbarView;
        }
        return nil;
    }
    return %orig;
}
%end

static UIWindow *menuWin(void) {
    if (gMenuWin) return gMenuWin;
    if (@available(iOS 13, *)) {
        for (UIScene *sc in [UIApplication sharedApplication].connectedScenes) {
            if (sc.activationState == UISceneActivationStateForegroundActive &&
                [sc isKindOfClass:[UIWindowScene class]]) {
                gMenuWin = [[UIWindow alloc] initWithWindowScene:(UIWindowScene *)sc];
                break;
            }
        }
    }
    if (!gMenuWin) gMenuWin = [[UIWindow alloc] initWithFrame:[UIScreen mainScreen].bounds];
    gMenuWin.windowLevel = UIWindowLevelAlert + 3;
    gMenuWin.rootViewController = [[UIViewController alloc] init];
    gMenuWin.backgroundColor = [UIColor clearColor];
    gMenuWin.hidden = YES;
    return gMenuWin;
}

static void hideMenu(void) {
    gMenuWin.hidden = YES;
    [findAppMainWindow() makeKeyWindow];
}

static void showAC(UIAlertController *ac) {
    UIWindow *w = menuWin();
    w.hidden = NO;
    [w makeKeyAndVisible];
    UIViewController *r = w.rootViewController;
    if (r.presentedViewController)
        [r dismissViewControllerAnimated:NO completion:^{ [r presentViewController:ac animated:YES completion:nil]; }];
    else [r presentViewController:ac animated:YES completion:nil];
}

static UIView *findBoardArea(UIView *view, int depth);

static void showDebugLog(void) {
    NSString *logStr;
    @synchronized(gLogLock) {
        logStr = gLog.count ? [gLog componentsJoinedByString:@"\n"] : @"No entries.";
    }
    UIAlertController *ac = [UIAlertController
        alertControllerWithTitle:@"Debug Log"
        message:logStr
        preferredStyle:UIAlertControllerStyleAlert];
    UIAlertAction *copyAct = [UIAlertAction actionWithTitle:@"Copy Logs" style:UIAlertActionStyleDefault
        handler:^(UIAlertAction *_) {
            [UIPasteboard generalPasteboard].string = logStr;
            hideMenu();
        }];
    @try {
        UIImage *copyImg = chSymbol(@"doc.on.doc", 16, UIImageSymbolWeightRegular);
        if (copyImg) [copyAct setValue:copyImg forKey:@"image"];
    } @catch (NSException *e) {}
    [ac addAction:copyAct];
    [ac addAction:[UIAlertAction actionWithTitle:@"Clear" style:UIAlertActionStyleDestructive
        handler:^(UIAlertAction *_) {
            @synchronized(gLogLock) { [gLog removeAllObjects]; }
            hideMenu();
        }]];
    [ac addAction:[UIAlertAction actionWithTitle:@"Close" style:UIAlertActionStyleCancel
        handler:^(UIAlertAction *_) { hideMenu(); }]];
    showAC(ac);
}

static void redrawArrows(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIView *b = gDrawBoard ?: gBoardView;
        if (b && b.window && gCurrentArrows.count) drawArrowsCore(b, detectBoardFlipped(b));
    });
}


@interface CHPad : UILabel @end
@implementation CHPad
- (void)drawTextInRect:(CGRect)r {
    [super drawTextInRect:UIEdgeInsetsInsetRect(r, UIEdgeInsetsMake(3, 9, 3, 9))];
}
- (CGSize)intrinsicContentSize {
    CGSize s = [super intrinsicContentSize];
    return CGSizeMake(s.width + 18, s.height + 6);
}
@end

static const NSInteger kEloLevels[] = {400,600,800,1000,1200,1400,1600,1800,2000,2200,2400,2800,3200,3500};
static const int kEloCount = 14;
static NSString *ecoName(void) {
    if (!gUciSeq || !gUciSeq.length) return nil;
    static NSDictionary<NSString *, NSString *> *sTable = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        sTable = @{
            @"e2e4 e7e5":                                   @"Open Game",
            @"e2e4 e7e5 g1f3 b8c6 f1b5":                    @"Ruy Lopez",
            @"e2e4 e7e5 g1f3 b8c6 f1b5 a7a6":               @"Ruy Lopez, Closed",
            @"e2e4 e7e5 g1f3 b8c6 f1b5 g8f6":               @"Ruy Lopez, Berlin",
            @"e2e4 e7e5 g1f3 b8c6 f1c4":                    @"Italian Game",
            @"e2e4 e7e5 g1f3 b8c6 d2d4":                    @"Scotch Game",
            @"e2e4 e7e5 g1f3 g8f6":                         @"Petrov Defense",
            @"e2e4 e7e5 g1f3 f8c5":                         @"Giuoco Piano",
            @"e2e4 e7e5 b1c3":                              @"Vienna Game",
            @"e2e4 e7e5 f2f4":                              @"King's Gambit",
            @"e2e4 c7c5":                                   @"Sicilian Defense",
            @"e2e4 c7c5 c2c3":                              @"Sicilian, Alapin",
            @"e2e4 c7c5 b1c3":                              @"Sicilian, Closed",
            @"e2e4 c7c5 g2g3":                              @"Sicilian, Fianchetto",
            @"e2e4 c7c5 g1f3 b8c6":                         @"Sicilian, Old",
            @"e2e4 c7c5 g1f3 d7d6":                         @"Sicilian, Open",
            @"e2e4 c7c5 g1f3 e7e6":                         @"Sicilian, French",
            @"e2e4 c7c5 g1f3 d7d6 d2d4 c5d4 g1d4 g8f6 b1c3 a7a6": @"Sicilian, Najdorf",
            @"e2e4 e7e6":                                   @"French Defense",
            @"e2e4 c7c6":                                   @"Caro-Kann Defense",
            @"e2e4 d7d6":                                   @"Pirc Defense",
            @"e2e4 d7d5":                                   @"Scandinavian Defense",
            @"e2e4 g8f6":                                   @"Alekhine Defense",
            @"d2d4 d7d5":                                   @"Closed Game",
            @"d2d4 d7d5 c2c4":                              @"Queen's Gambit",
            @"d2d4 d7d5 c2c4 e7e6":                         @"Queen's Gambit Declined",
            @"d2d4 d7d5 c2c4 c7c6":                         @"Slav Defense",
            @"d2d4 d7d5 c2c4 d5c4":                         @"Queen's Gambit Accepted",
            @"d2d4 g8f6":                                   @"Indian Defense",
            @"d2d4 g8f6 c2c4 e7e6":                         @"Indian, Queen's",
            @"d2d4 g8f6 c2c4 g7g6":                         @"King's Indian / Grünfeld",
            @"d2d4 g8f6 g1f3 g7g6":                         @"King's Indian Attack",
            @"d2d4 f7f5":                                   @"Dutch Defense",
            @"c2c4":                                        @"English Opening",
            @"c2c4 e7e5":                                   @"English, Reversed Sicilian",
            @"c2c4 g8f6":                                   @"English, Anglo-Indian",
            @"g1f3 d7d5 c2c4":                              @"Réti Opening",
            @"f2f4":                                        @"Bird's Opening",
        };
    });
    NSString *seq = [gUciSeq stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
    __block NSString *best = nil;
    __block NSUInteger bestLen = 0;
    [sTable enumerateKeysAndObjectsUsingBlock:^(NSString *k, NSString *v, BOOL *stop) {
        if ([seq hasPrefix:k] && k.length > bestLen) { best = v; bestLen = k.length; }
    }];
    return best;
}

static NSString *eloTierName(NSInteger e) {    if (e < 600)  return @"Novice";        if (e < 800)  return @"Beginner";
    if (e < 1000) return @"Casual";        if (e < 1200) return @"Improving";
    if (e < 1400) return @"Intermediate";  if (e < 1600) return @"Club";
    if (e < 1800) return @"Strong Club";   if (e < 2000) return @"Expert";
    if (e < 2200) return @"Cand. Master";  if (e < 2400) return @"Master";
    if (e < 2800) return @"IM / GM";       if (e < 3200) return @"Super-GM";
    if (e < 3500) return @"Engine";        return @"Maximum";
}
static const NSInteger kMaiaLevels[] = {600,700,800,900,1000,1100,1200,1300,1400,1500,1600,1700,
                                        1800,1900,2000,2100,2200,2300,2400,2500,2600,2700,2800,2900};
static const int kMaiaLevelCount = 24;

static const NSInteger *activeEloLevels(int *outCount) {
    if (gUseMaia) { *outCount = kMaiaLevelCount; return kMaiaLevels; }
    *outCount = kEloCount; return kEloLevels;
}
static int activeEloNearestIndex(NSInteger e) {
    int c = 0; const NSInteger *l = activeEloLevels(&c);
    int best = 0; long bd = LONG_MAX;
    for (int i = 0; i < c; i++) { long d = labs((long)(l[i] - e)); if (d < bd) { bd = d; best = i; } }
    return best;
}
static NSInteger activeEloForIndex(int i) {
    int c = 0; const NSInteger *l = activeEloLevels(&c);
    if (i < 0) i = 0; if (i >= c) i = c - 1;
    return l[i];
}
static void clampGeloToActiveRange(void) {
    int c = 0; const NSInteger *l = activeEloLevels(&c);
    if (gElo < l[0]) gElo = l[0];
    if (gElo > l[c-1]) gElo = l[c-1];
}

@interface CHSettingsPanel : UIView {
    UIView      *_card;
    UIStackView *_stack;
    UIScrollView *_scroll;
    UILabel     *_eloValue;
    UIImageView *_eloWarnIcon;
    UILabel     *_eloTier;
    UILabel     *_apDelayValue;
    UILabel     *_apJitterValue;
    UILabel     *_apSecondPctValue;
    UILabel     *_opValue;
}
@end

@implementation CHSettingsPanel

+ (void)show {
    UIWindow *w = menuWin();
    w.hidden = NO; [w makeKeyAndVisible];
    UIView *root = w.rootViewController.view;
    for (UIView *v in [root.subviews copy])
        if ([v isKindOfClass:[CHSettingsPanel class]]) [v removeFromSuperview];
    CHSettingsPanel *p = [[CHSettingsPanel alloc] initWithFrame:root.bounds];
    p.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [root addSubview:p];
    [p build];
    [p animateIn];
}

- (instancetype)initWithFrame:(CGRect)f {
    if ((self = [super initWithFrame:f])) {
        self.backgroundColor = [UIColor clearColor];
        UITapGestureRecognizer *t = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(bgTap:)];
        t.cancelsTouchesInView = NO;
        [self addGestureRecognizer:t];
    }
    return self;
}

- (void)bgTap:(UITapGestureRecognizer *)g {
    CGPoint p = [g locationInView:self];
    if (_card && CGRectContainsPoint(_card.frame, p)) return;
    [self animateOut];
}

- (UILabel *)lbl:(NSString *)t size:(CGFloat)s weight:(UIFontWeight)w color:(UIColor *)c {
    UILabel *l = [[UILabel alloc] init];
    l.text = t; l.textColor = c; l.font = [UIFont systemFontOfSize:s weight:w];
    l.numberOfLines = 1;
    NSLayoutConstraint *h = [l.heightAnchor constraintGreaterThanOrEqualToConstant:ceil(s * 1.35)];
    h.priority = 999; h.active = YES;
    return l;
}

- (UIView *)sep {
    UIView *s = [[UIView alloc] init];
    s.backgroundColor = [UIColor colorWithWhite:1 alpha:0.08];
    [s.heightAnchor constraintEqualToConstant:1].active = YES;
    return s;
}

- (UIView *)sliderRow:(UISlider *)s {
    s.translatesAutoresizingMaskIntoConstraints = NO;
    NSLayoutConstraint *h = [s.heightAnchor constraintEqualToConstant:32];
    h.priority = 999; h.active = YES;
    UIView *box = [[UIView alloc] init];
    [box addSubview:s];
    [NSLayoutConstraint activateConstraints:@[
        [s.topAnchor constraintEqualToAnchor:box.topAnchor constant:2],
        [s.bottomAnchor constraintEqualToAnchor:box.bottomAnchor constant:-2],
        [s.leadingAnchor constraintEqualToAnchor:box.leadingAnchor],
        [s.trailingAnchor constraintEqualToAnchor:box.trailingAnchor]]];
    return box;
}

- (UILabel *)sectionLabel:(NSString *)t {
    UILabel *l = [[UILabel alloc] init];
    l.text = t.uppercaseString;
    l.font = [UIFont systemFontOfSize:11 weight:UIFontWeightSemibold];
    l.textColor = [UIColor colorWithWhite:1 alpha:0.45];
    NSMutableAttributedString *attr = [[NSMutableAttributedString alloc] initWithString:l.text attributes:@{
        NSFontAttributeName: l.font,
        NSForegroundColorAttributeName: l.textColor,
        NSKernAttributeName: @1.2
    }];
    l.attributedText = attr;
    NSLayoutConstraint *h = [l.heightAnchor constraintGreaterThanOrEqualToConstant:16];
    h.priority = 999; h.active = YES;
    return l;
}

- (UIView *)group:(UIView *)inner {
    UIView *box = [[UIView alloc] init];
    box.backgroundColor = [UIColor colorWithWhite:1 alpha:0.06];
    box.layer.cornerRadius = 14;
    inner.translatesAutoresizingMaskIntoConstraints = NO;
    [box addSubview:inner];
    [NSLayoutConstraint activateConstraints:@[
        [inner.topAnchor constraintEqualToAnchor:box.topAnchor constant:12],
        [inner.bottomAnchor constraintEqualToAnchor:box.bottomAnchor constant:-12],
        [inner.leadingAnchor constraintEqualToAnchor:box.leadingAnchor constant:14],
        [inner.trailingAnchor constraintEqualToAnchor:box.trailingAnchor constant:-14]]];
    return box;
}

- (UIView *)rowTitle:(NSString *)t control:(UIView *)ctrl {
    UILabel *l = [self lbl:t size:15 weight:UIFontWeightMedium color:UIColor.whiteColor];
    NSMutableArray *arr = [NSMutableArray array];
    if (ctrl) {
        ctrl.translatesAutoresizingMaskIntoConstraints = NO;
        [arr addObject:l];
        [arr addObject:ctrl];
    } else {
        [arr addObject:l];
    }
    UIStackView *h = [[UIStackView alloc] initWithArrangedSubviews:arr];
    h.axis = UILayoutConstraintAxisHorizontal; h.alignment = UIStackViewAlignmentCenter;
    h.distribution = UIStackViewDistributionFill;
    [l setContentHuggingPriority:250 forAxis:UILayoutConstraintAxisHorizontal];
    if (ctrl) {
        [ctrl setContentHuggingPriority:1000 forAxis:UILayoutConstraintAxisHorizontal];
        [ctrl setContentCompressionResistancePriority:1000 forAxis:UILayoutConstraintAxisHorizontal];
        if ([ctrl isKindOfClass:[UISlider class]]) [ctrl.widthAnchor constraintEqualToConstant:150].active = YES;
    }
    return h;
}

- (void)styleSeg:(UISegmentedControl *)s {
    if (@available(iOS 13, *)) {
        s.selectedSegmentTintColor = CH_ACCENT;
        s.backgroundColor = [UIColor colorWithWhite:1 alpha:0.1];
        [s setTitleTextAttributes:@{NSForegroundColorAttributeName:UIColor.whiteColor} forState:UIControlStateNormal];
        [s setTitleTextAttributes:@{NSForegroundColorAttributeName:UIColor.whiteColor} forState:UIControlStateSelected];
    }
    [s setContentHuggingPriority:1000 forAxis:UILayoutConstraintAxisHorizontal];
}

- (UISwitch *)switchOn:(BOOL)on sel:(SEL)sel {
    UISwitch *sw = [[UISwitch alloc] init];
    sw.on = on; sw.onTintColor = CH_ACCENT;
    [sw addTarget:self action:sel forControlEvents:UIControlEventValueChanged];
    return sw;
}

- (UIView *)iconBadge:(NSString *)sym color:(UIColor *)col {
    UIView *box = [[UIView alloc] init];
    box.backgroundColor = [col colorWithAlphaComponent:0.9];
    box.layer.cornerRadius = 7;
    box.clipsToBounds = YES;
    UIImageView *iv = [[UIImageView alloc] initWithImage:chSymbol(sym, 12, UIImageSymbolWeightBold)];
    iv.tintColor = UIColor.whiteColor;
    iv.contentMode = UIViewContentModeScaleAspectFit;
    iv.translatesAutoresizingMaskIntoConstraints = NO;
    [box addSubview:iv];
    [NSLayoutConstraint activateConstraints:@[
        [box.widthAnchor constraintEqualToConstant:24],
        [box.heightAnchor constraintEqualToConstant:24],
        [iv.centerXAnchor constraintEqualToAnchor:box.centerXAnchor],
        [iv.centerYAnchor constraintEqualToAnchor:box.centerYAnchor],
        [iv.widthAnchor constraintEqualToConstant:14],
        [iv.heightAnchor constraintEqualToConstant:14]
    ]];
    return box;
}

- (UIButton *)bigBtn:(NSString *)t color:(UIColor *)col sel:(SEL)sel {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
    [b setTitle:t forState:UIControlStateNormal];
    [b setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    b.titleLabel.font = [UIFont boldSystemFontOfSize:16];
    b.backgroundColor = col; b.layer.cornerRadius = 12;
    [b.heightAnchor constraintEqualToConstant:48].active = YES;
    [b addTarget:self action:sel forControlEvents:UIControlEventTouchUpInside];
    return b;
}

- (UIButton *)smallBtn:(NSString *)t icon:(NSString *)sym sel:(SEL)sel {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
    [b setTitle:t forState:UIControlStateNormal];
    [b setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    b.tintColor = UIColor.whiteColor;
    b.titleLabel.font = [UIFont systemFontOfSize:14 weight:UIFontWeightMedium];
    UIImage *img = chSymbol(sym, 14, UIImageSymbolWeightMedium);
    if (img) {
        [b setImage:img forState:UIControlStateNormal];
        b.imageEdgeInsets = UIEdgeInsetsMake(0, -6, 0, 6);
    }
    b.backgroundColor = [UIColor colorWithWhite:1 alpha:0.1]; b.layer.cornerRadius = 12;
    [b.heightAnchor constraintEqualToConstant:44].active = YES;
    [b addTarget:self action:sel forControlEvents:UIControlEventTouchUpInside];
    return b;
}

- (UIView *)statsCard {
    UIView *c = [[UIView alloc] init];
    c.backgroundColor = [UIColor colorWithWhite:1 alpha:0.06];
    c.layer.cornerRadius = 14;
    UIView *content;
    if (!(gTrackQuality && gAccCount > 0)) {
        content = [self lbl:(gTrackQuality ? @"Play a move and your accuracy + move grades appear here."
                                           : @"Move Analysis is off — turn it on below to grade your moves.")
                       size:13 weight:UIFontWeightRegular color:[UIColor colorWithWhite:0.6 alpha:1]];
    } else {
        double acc = gAccSum / gAccCount;
        UIColor *accCol = acc >= 90 ? CH_ACCENT : (acc >= 75 ? [UIColor systemYellowColor] : [UIColor systemOrangeColor]);
        UILabel *big = [self lbl:[NSString stringWithFormat:@"%.0f%%", acc] size:40 weight:UIFontWeightHeavy color:accCol];
        UILabel *cap = [self lbl:[NSString stringWithFormat:@"Accuracy · %d moves", gAccCount] size:12 weight:UIFontWeightRegular color:[UIColor colorWithWhite:0.6 alpha:1]];
        UIStackView *top = [[UIStackView alloc] initWithArrangedSubviews:@[big, cap]];
        top.axis = UILayoutConstraintAxisVertical; top.alignment = UIStackViewAlignmentLeading;

        UIStackView *breakdown = [[UIStackView alloc] init];
        breakdown.axis = UILayoutConstraintAxisVertical; breakdown.spacing = 6;
        for (int i = 0; i < Q_COUNT; i++) {
            UIView *sym = [self iconBadge:qIconName(i) color:qColor(i)];
            [sym setContentHuggingPriority:1000 forAxis:UILayoutConstraintAxisHorizontal];
            UILabel *name = [self lbl:qName(i) size:13 weight:UIFontWeightMedium color:UIColor.whiteColor];
            UIStackView *left = [[UIStackView alloc] initWithArrangedSubviews:@[sym, name]];
            left.axis = UILayoutConstraintAxisHorizontal; left.spacing = 8; left.alignment = UIStackViewAlignmentCenter;
            [left setContentHuggingPriority:250 forAxis:UILayoutConstraintAxisHorizontal];
            UILabel *cnt = [self lbl:[NSString stringWithFormat:@"%d  (%.0f%%)", gQ[i],
                                      gAccCount ? gQ[i] * 100.0 / gAccCount : 0]
                                 size:13 weight:UIFontWeightSemibold color:qColor(i)];
            cnt.textAlignment = NSTextAlignmentRight;
            [cnt setContentHuggingPriority:1000 forAxis:UILayoutConstraintAxisHorizontal];
            UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[left, cnt]];
            row.axis = UILayoutConstraintAxisHorizontal; row.distribution = UIStackViewDistributionFill;
            [breakdown addArrangedSubview:row];
        }

        NSMutableArray *parts = [@[top, breakdown] mutableCopy];
        if (gLastMoveQuality.length)
            [parts addObject:[self lbl:[@"Last move: " stringByAppendingString:gLastMoveQuality]
                                   size:12 weight:UIFontWeightMedium color:[UIColor colorWithWhite:0.75 alpha:1]]];
        UIStackView *col = [[UIStackView alloc] initWithArrangedSubviews:parts];
        col.axis = UILayoutConstraintAxisVertical; col.spacing = 12;
        content = col;
    }
    content.translatesAutoresizingMaskIntoConstraints = NO;
    [c addSubview:content];
    [NSLayoutConstraint activateConstraints:@[
        [content.topAnchor constraintEqualToAnchor:c.topAnchor constant:14],
        [content.bottomAnchor constraintEqualToAnchor:c.bottomAnchor constant:-14],
        [content.leadingAnchor constraintEqualToAnchor:c.leadingAnchor constant:14],
        [content.trailingAnchor constraintEqualToAnchor:c.trailingAnchor constant:-14]]];
    return c;
}

- (void)build {
    UIBlurEffect *blur = [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemMaterialDark];
    UIVisualEffectView *card = [[UIVisualEffectView alloc] initWithEffect:blur];
    card.translatesAutoresizingMaskIntoConstraints = NO;
    card.layer.cornerRadius = 24; card.layer.masksToBounds = YES;
    if (@available(iOS 11, *)) card.layer.maskedCorners = kCALayerMinXMinYCorner | kCALayerMaxXMinYCorner;
    [self addSubview:card];
    _card = card;

    UIView *grab = [[UIView alloc] init];
    grab.translatesAutoresizingMaskIntoConstraints = NO;
    grab.backgroundColor = [UIColor colorWithWhite:1 alpha:0.25];
    grab.layer.cornerRadius = 2.5;
    [card.contentView addSubview:grab];

    UIScrollView *scroll = [[UIScrollView alloc] init];
    scroll.translatesAutoresizingMaskIntoConstraints = NO;
    [card.contentView addSubview:scroll];

    UIStackView *stack = [[UIStackView alloc] init];
    stack.axis = UILayoutConstraintAxisVertical; stack.spacing = 14;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [scroll addSubview:stack];
    _stack = stack;
    _scroll = scroll;

    CGFloat bottomPad = 16;
    if (@available(iOS 11, *)) bottomPad += self.safeAreaInsets.bottom;
    CGFloat maxScroll = self.bounds.size.height * 0.85 - 22;

    [NSLayoutConstraint activateConstraints:@[
        [card.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
        [card.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
        [card.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],

        [grab.topAnchor constraintEqualToAnchor:card.contentView.topAnchor constant:8],
        [grab.centerXAnchor constraintEqualToAnchor:card.contentView.centerXAnchor],
        [grab.widthAnchor constraintEqualToConstant:40],
        [grab.heightAnchor constraintEqualToConstant:5],

        [scroll.topAnchor constraintEqualToAnchor:card.contentView.topAnchor constant:22],
        [scroll.leadingAnchor constraintEqualToAnchor:card.contentView.leadingAnchor],
        [scroll.trailingAnchor constraintEqualToAnchor:card.contentView.trailingAnchor],
        [scroll.bottomAnchor constraintEqualToAnchor:card.contentView.bottomAnchor],

        [stack.topAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.topAnchor],
        [stack.bottomAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.bottomAnchor constant:-bottomPad],
        [stack.leadingAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.leadingAnchor constant:20],
        [stack.trailingAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.trailingAnchor constant:-20]]];

    NSLayoutConstraint *fit = [scroll.heightAnchor constraintEqualToAnchor:stack.heightAnchor constant:bottomPad];
    fit.priority = 750; fit.active = YES;
    NSLayoutConstraint *cap = [scroll.heightAnchor constraintLessThanOrEqualToConstant:maxScroll];
    cap.priority = 1000; cap.active = YES;

    [self populate];
}

- (void)populate {
    @try {
        for (UIView *v in [_stack.arrangedSubviews copy]) { [_stack removeArrangedSubview:v]; [v removeFromSuperview]; }

        UIButton *x = [UIButton buttonWithType:UIButtonTypeSystem];
        [x setImage:chSymbol(@"xmark", 16, UIImageSymbolWeightBold) forState:UIControlStateNormal];
        x.tintColor = [UIColor colorWithWhite:0.7 alpha:1];
        [x addTarget:self action:@selector(closeTap) forControlEvents:UIControlEventTouchUpInside];
        [x setContentHuggingPriority:1000 forAxis:UILayoutConstraintAxisHorizontal];
        [x.widthAnchor constraintEqualToConstant:32].active = YES;
        [x.heightAnchor constraintEqualToConstant:32].active = YES;
        UIStackView *hdr = [[UIStackView alloc] initWithArrangedSubviews:@[
            [self lbl:@"Chess Assistant" size:22 weight:UIFontWeightBold color:UIColor.whiteColor], x]];
        hdr.axis = UILayoutConstraintAxisHorizontal; hdr.alignment = UIStackViewAlignmentCenter;
        [_stack addArrangedSubview:hdr];

        NSString *assistStr = (gAssistSide == 1) ? @"White" :
                              (gAssistSide == 2) ? @"Black" :
                              (gAssistSide == 3) ? @"Both" : @"Auto";
        NSString *pieceStr = (gAssistPiece > 0) ? [NSString stringWithFormat:@" · %@", assistPieceName(gAssistPiece)] : @"";
        NSString *sub = [NSString stringWithFormat:@"%@ · Depth %ld · %@ · %@ (%@)%@",
            gEnabled ? @"Active" : @"Paused",
            (long)eloToDepth(gElo),
            gUseMaia ? @"Maia" : @"Stockfish",
            assistStr,
            gMyColor == 0 ? @"W" : (gMyColor == 1 ? @"B" : @"—"),
            pieceStr];
        UILabel *subLbl = [self lbl:sub size:13 weight:UIFontWeightSemibold color:[UIColor colorWithWhite:0.75 alpha:1]];
        [_stack addArrangedSubview:subLbl];
        [_stack setCustomSpacing:12 afterView:hdr];

        NSString *eco = ecoName();
        if (eco.length) {
            UIColor *ecoCol = [UIColor colorWithRed:0.55 green:0.75 blue:0.95 alpha:1];
            UIImageView *ecoIcon = [[UIImageView alloc] initWithImage:chSymbol(@"book.fill", 12, UIImageSymbolWeightSemibold)];
            ecoIcon.tintColor = ecoCol;
            ecoIcon.contentMode = UIViewContentModeScaleAspectFit;
            [ecoIcon.widthAnchor constraintEqualToConstant:15].active = YES;
            [ecoIcon.heightAnchor constraintEqualToConstant:15].active = YES;
            UILabel *ecoLbl = [self lbl:eco size:12 weight:UIFontWeightSemibold color:ecoCol];
            UIStackView *ecoRow = [[UIStackView alloc] initWithArrangedSubviews:@[ecoIcon, ecoLbl]];
            ecoRow.axis = UILayoutConstraintAxisHorizontal; ecoRow.spacing = 6; ecoRow.alignment = UIStackViewAlignmentCenter;
            [_stack addArrangedSubview:ecoRow];
            [_stack setCustomSpacing:10 afterView:subLbl];
        }

        UIView *stats = [self statsCard];
        [_stack addArrangedSubview:stats];

        // ---- ENGINE ----
        [_stack addArrangedSubview:[self sectionLabel:@"Engine"]];
        int eloCnt = 0; const NSInteger *eloLvls = activeEloLevels(&eloCnt);

        UISegmentedControl *engSeg = [[UISegmentedControl alloc] initWithItems:@[@"SF18", @"MAIA"]];
        engSeg.selectedSegmentIndex = gUseMaia ? 1 : 0;
        [self styleSeg:engSeg];
        [engSeg addTarget:self action:@selector(engSeg:) forControlEvents:UIControlEventValueChanged];

        UISegmentedControl *assistSeg = [[UISegmentedControl alloc] initWithItems:@[@"Auto", @"White", @"Black", @"Both"]];
        assistSeg.selectedSegmentIndex = MIN(3, MAX(0, (int)gAssistSide));
        [self styleSeg:assistSeg];
        [assistSeg addTarget:self action:@selector(assistSeg:) forControlEvents:UIControlEventValueChanged];

        UIStackView *pieceRow = [[UIStackView alloc] init];
        pieceRow.axis = UILayoutConstraintAxisHorizontal;
        pieceRow.distribution = UIStackViewDistributionFillEqually;
        pieceRow.spacing = 6;
        for (NSInteger pIdx = 0; pIdx <= 6; pIdx++) {
            UIButton *pb = [UIButton buttonWithType:UIButtonTypeSystem];
            pb.tag = pIdx;
            BOOL sel = (gAssistPiece == pIdx);
            pb.backgroundColor = sel ? CH_ACCENT : [UIColor colorWithWhite:1 alpha:0.1];
            pb.tintColor = UIColor.whiteColor;
            pb.layer.cornerRadius = 8;
            if (pIdx == 0) {
                [pb setTitle:@"All" forState:UIControlStateNormal];
                [pb setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
                pb.titleLabel.font = [UIFont systemFontOfSize:12 weight:UIFontWeightSemibold];
            } else {
                UIImage *pImg = chPieceVectorIcon(pIdx, 18);
                if (pImg) [pb setImage:pImg forState:UIControlStateNormal];
            }
            [pb.heightAnchor constraintEqualToConstant:34].active = YES;
            [pb addTarget:self action:@selector(assistPieceTap:) forControlEvents:UIControlEventTouchUpInside];
            [pieceRow addArrangedSubview:pb];
        }
        UIStackView *pieceWrap = [[UIStackView alloc] initWithArrangedSubviews:@[
            [self lbl:@"Assist Piece" size:15 weight:UIFontWeightMedium color:UIColor.whiteColor],
            pieceRow
        ]];
        pieceWrap.axis = UILayoutConstraintAxisVertical;
        pieceWrap.spacing = 8;

        _eloValue = [self lbl:[NSString stringWithFormat:@"%ld", (long)gElo]
                         size:16 weight:UIFontWeightSemibold color:CH_ACCENT];
        _eloWarnIcon = [[UIImageView alloc] initWithImage:chSymbol(@"exclamationmark.triangle.fill", 13, UIImageSymbolWeightSemibold)];
        _eloWarnIcon.tintColor = [UIColor systemOrangeColor];
        _eloWarnIcon.contentMode = UIViewContentModeScaleAspectFit;
        [_eloWarnIcon.widthAnchor constraintEqualToConstant:16].active = YES;
        [_eloWarnIcon.heightAnchor constraintEqualToConstant:16].active = YES;
        _eloWarnIcon.hidden = !(!gUseMaia && gElo > 1500);

        NSString *tierText = gUseMaia
            ? [NSString stringWithFormat:@"%@ · tuned for Maia (%ld–%ld)", eloTierName(gElo), (long)eloLvls[0], (long)eloLvls[eloCnt-1]]
            : eloTierName(gElo);
        _eloTier  = [self lbl:tierText size:12 weight:UIFontWeightRegular color:[UIColor colorWithWhite:0.6 alpha:1]];
        [_eloValue setContentHuggingPriority:1000 forAxis:UILayoutConstraintAxisHorizontal];
        UIStackView *eloRight = [[UIStackView alloc] initWithArrangedSubviews:@[_eloWarnIcon, _eloValue]];
        eloRight.axis = UILayoutConstraintAxisHorizontal; eloRight.spacing = 5; eloRight.alignment = UIStackViewAlignmentCenter;
        [eloRight setContentHuggingPriority:1000 forAxis:UILayoutConstraintAxisHorizontal];

        UISlider *elo = [[UISlider alloc] init];
        elo.minimumValue = 0; elo.maximumValue = eloCnt - 1; elo.value = activeEloNearestIndex(gElo);
        elo.minimumTrackTintColor = CH_ACCENT;
        [elo addTarget:self action:@selector(eloSlide:) forControlEvents:UIControlEventValueChanged];
        [elo addTarget:self action:@selector(eloDone:) forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside];
        NSString *strengthTitle = gUseMaia ? @"Strength (Human-like)" : @"Strength (ELO)";
        UIStackView *eloHdr = [[UIStackView alloc] initWithArrangedSubviews:@[
            [self lbl:strengthTitle size:15 weight:UIFontWeightMedium color:UIColor.whiteColor], eloRight]];
        eloHdr.axis = UILayoutConstraintAxisHorizontal; eloHdr.distribution = UIStackViewDistributionFill;
        UIStackView *eloCol = [[UIStackView alloc] initWithArrangedSubviews:@[
            [self rowTitle:@"Engine" control:engSeg], [self sep],
            [self rowTitle:@"Assist Side" control:assistSeg], [self sep],
            pieceWrap, [self sep],
            eloHdr, [self sliderRow:elo], _eloTier]];
        eloCol.axis = UILayoutConstraintAxisVertical; eloCol.spacing = 8;
        [_stack addArrangedSubview:[self group:eloCol]];

        // ---- DISPLAY ----
        [_stack addArrangedSubview:[self sectionLabel:@"Display"]];

        UISegmentedControl *evalSeg = [[UISegmentedControl alloc] initWithItems:@[@"Centipawn", @"Win %"]];
        evalSeg.selectedSegmentIndex = gShowWinPct ? 1 : 0; [self styleSeg:evalSeg];
        [evalSeg addTarget:self action:@selector(evalSeg:) forControlEvents:UIControlEventValueChanged];
        UISegmentedControl *arrSeg = [[UISegmentedControl alloc] initWithItems:@[@"1", @"2", @"3"]];
        arrSeg.selectedSegmentIndex = MIN(2, MAX(0, (int)gArrowCount - 1)); [self styleSeg:arrSeg];
        [arrSeg addTarget:self action:@selector(arrSeg:) forControlEvents:UIControlEventValueChanged];
        UISegmentedControl *thickSeg = [[UISegmentedControl alloc] initWithItems:@[@"Thin", @"Med", @"Thick"]];
        thickSeg.selectedSegmentIndex = gArrowThick < 0.85 ? 0 : (gArrowThick > 1.2 ? 2 : 1); [self styleSeg:thickSeg];
        [thickSeg addTarget:self action:@selector(thickSeg:) forControlEvents:UIControlEventValueChanged];

        _opValue = [self lbl:[NSString stringWithFormat:@"%d%%", (int)round(gArrowAlpha * 100)]
                         size:15 weight:UIFontWeightSemibold color:CH_ACCENT];
        [_opValue setContentHuggingPriority:1000 forAxis:UILayoutConstraintAxisHorizontal];
        UISlider *op = [[UISlider alloc] init];
        op.minimumValue = 0.3; op.maximumValue = 1.0; op.value = gArrowAlpha; op.minimumTrackTintColor = CH_ACCENT;
        [op addTarget:self action:@selector(opSlide:) forControlEvents:UIControlEventValueChanged];

        UIStackView *grp = [[UIStackView alloc] initWithArrangedSubviews:@[
            [self rowTitle:@"Evaluation" control:evalSeg], [self sep],
            [self rowTitle:@"Arrows" control:arrSeg], [self sep],
            [self rowTitle:@"Thickness" control:thickSeg], [self sep],
            [self rowTitle:@"Eval Bar" control:[self switchOn:gShowEvalBar sel:@selector(swEvalBar:)]], [self sep],
            [self rowTitle:@"Opacity" control:_opValue],
            [self sliderRow:op]]];
        grp.axis = UILayoutConstraintAxisVertical; grp.spacing = 12;
        [_stack addArrangedSubview:[self group:grp]];

        // ---- FEATURES ----
        [_stack addArrangedSubview:[self sectionLabel:@"Features"]];

        NSMutableArray *swRows = [NSMutableArray array];
        [swRows addObject:[self rowTitle:@"Move Analysis" control:[self switchOn:gTrackQuality sel:@selector(swAnalysis:)]]];
        [swRows addObject:[self sep]];
        [swRows addObject:[self rowTitle:@"Eval Labels" control:[self switchOn:gShowEvalLabels sel:@selector(swLabels:)]]];
        [swRows addObject:[self sep]];
        [swRows addObject:[self rowTitle:@"Color by Eval" control:[self switchOn:gArrowEvalColor sel:@selector(swColor:)]]];
        [swRows addObject:[self sep]];
        [swRows addObject:[self rowTitle:@"Stalemate Guard" control:[self switchOn:gStalemateGuard sel:@selector(swStalemateGuard:)]]];
        [swRows addObject:[self lbl:@"Highlights all seen squares when Assistant is paused and opponent has only a King." size:11 weight:UIFontWeightRegular color:[UIColor colorWithWhite:0.5 alpha:1]]];
        [swRows addObject:[self sep]];
        [swRows addObject:[self rowTitle:@"Draw Mode" control:[self switchOn:gDrawMode sel:@selector(swDrawMode:)]]];
        [swRows addObject:[self lbl:@"Drag on board to draw move arrows, or tap squares to highlight." size:11 weight:UIFontWeightRegular color:[UIColor colorWithWhite:0.5 alpha:1]]];
        UIStackView *sw = [[UIStackView alloc] initWithArrangedSubviews:swRows];
        sw.axis = UILayoutConstraintAxisVertical; sw.spacing = 12;
        [_stack addArrangedSubview:[self group:sw]];

        // ---- AUTO PLAY ----
        [_stack addArrangedSubview:[self sectionLabel:@"Auto Play"]];

        _apDelayValue = [self lbl:[NSString stringWithFormat:@"%.1fs", gAutoPlayDelay]
                             size:15 weight:UIFontWeightSemibold color:CH_ACCENT];
        [_apDelayValue setContentHuggingPriority:1000 forAxis:UILayoutConstraintAxisHorizontal];
        UISlider *apDelay = [[UISlider alloc] init];
        apDelay.minimumValue = 0.0; apDelay.maximumValue = 5.0;
        apDelay.value = gAutoPlayDelay; apDelay.minimumTrackTintColor = CH_ACCENT;
        [apDelay addTarget:self action:@selector(apDelaySlide:) forControlEvents:UIControlEventValueChanged];
        [apDelay addTarget:self action:@selector(apDelayDone:) forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside];

        _apJitterValue = [self lbl:[NSString stringWithFormat:@"±%.1fs", gAutoPlayJitterRange]
                              size:15 weight:UIFontWeightSemibold color:CH_ACCENT];
        [_apJitterValue setContentHuggingPriority:1000 forAxis:UILayoutConstraintAxisHorizontal];
        UISlider *apJitter = [[UISlider alloc] init];
        apJitter.minimumValue = 0.0; apJitter.maximumValue = 2.0;
        apJitter.value = gAutoPlayJitterRange; apJitter.minimumTrackTintColor = CH_ACCENT;
        [apJitter addTarget:self action:@selector(apJitterSlide:) forControlEvents:UIControlEventValueChanged];
        [apJitter addTarget:self action:@selector(apJitterDone:) forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside];

        _apSecondPctValue = [self lbl:[NSString stringWithFormat:@"%ld%%", (long)gAutoPlaySecondBestPct]
                     size:15 weight:UIFontWeightSemibold color:CH_ACCENT];
        [_apSecondPctValue setContentHuggingPriority:1000 forAxis:UILayoutConstraintAxisHorizontal];
        UISlider *apSecondPct = [[UISlider alloc] init];
        apSecondPct.minimumValue = 0.0; apSecondPct.maximumValue = 50.0;
        apSecondPct.value = gAutoPlaySecondBestPct; apSecondPct.minimumTrackTintColor = CH_ACCENT;
        [apSecondPct addTarget:self action:@selector(apSecondPctSlide:) forControlEvents:UIControlEventValueChanged];
        [apSecondPct addTarget:self action:@selector(apSecondPctDone:) forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside];

        UIStackView *apCol = [[UIStackView alloc] initWithArrangedSubviews:@[
            [self rowTitle:@"Auto Play" control:[self switchOn:gAutoPlay sel:@selector(swAutoPlay:)]],
            [self sep],
            [self rowTitle:@"Move Delay" control:_apDelayValue],
            [self sliderRow:apDelay],
            [self sep],
            [self rowTitle:@"Jitter" control:[self switchOn:gAutoPlayJitterEnabled sel:@selector(swAutoJitter:)]],
            [self rowTitle:@"Jitter Range" control:_apJitterValue],
            [self sliderRow:apJitter],
            [self sep],
            [self rowTitle:@"2nd Move Chance" control:[self switchOn:gAutoPlaySecondBest sel:@selector(swAutoSecondBest:)]],
            [self rowTitle:@"2nd Move %" control:_apSecondPctValue],
            [self sliderRow:apSecondPct],
            [self lbl:@"Wait after opponent's move before auto playing." size:11 weight:UIFontWeightRegular color:[UIColor colorWithWhite:0.5 alpha:1]]]];
        apCol.axis = UILayoutConstraintAxisVertical; apCol.spacing = 12;
        [_stack addArrangedSubview:[self group:apCol]];

        // ---- CONTROLS ----
        [_stack addArrangedSubview:[self sectionLabel:@"Controls"]];

        [_stack addArrangedSubview:[self bigBtn:(gEnabled ? @"Pause Assistant" : @"Enable Assistant")
                                          color:(gEnabled ? [UIColor systemRedColor] : CH_ACCENT)
                                            sel:@selector(enableTap)]];
        UIStackView *quickRow = [[UIStackView alloc] initWithArrangedSubviews:@[
            [self smallBtn:@"Ban-Safe Preset" icon:@"checkmark.shield.fill" sel:@selector(preferredTap)],
            [self smallBtn:(gDrawMode ? @"Exit Draw Mode" : @"Draw Lines") icon:@"pencil.tip" sel:@selector(drawLinesTap)]]];
        quickRow.axis = UILayoutConstraintAxisHorizontal; quickRow.distribution = UIStackViewDistributionFillEqually; quickRow.spacing = 10;
        ((UIButton *)quickRow.arrangedSubviews.firstObject).backgroundColor = [CH_ACCENT colorWithAlphaComponent:0.25];
        [_stack addArrangedSubview:quickRow];
        UIStackView *copyRow = [[UIStackView alloc] initWithArrangedSubviews:@[
            [self smallBtn:@"Copy FEN" icon:@"doc.on.doc" sel:@selector(copyFenTap)],
            [self smallBtn:@"Copy PGN" icon:@"doc.text" sel:@selector(pgnTap)]]];
        copyRow.axis = UILayoutConstraintAxisHorizontal; copyRow.distribution = UIStackViewDistributionFillEqually; copyRow.spacing = 10;
        [_stack addArrangedSubview:copyRow];
        [_stack addArrangedSubview:[self smallBtn:@"Debug Log" icon:@"terminal" sel:@selector(debugTap)]];

        [_scroll setContentOffset:CGPointZero];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.4 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            NSMutableString *dump = [NSMutableString string];
            for (UIView *v in _stack.arrangedSubviews) {
                [dump appendFormat:@"[%@ %@] ", NSStringFromClass([v class]), NSStringFromCGRect(v.frame)];
            }
            dbg([NSString stringWithFormat:@"PANEL LAYOUT scroll=%@ stack=%@\n%@", NSStringFromCGRect(_scroll.frame), NSStringFromCGRect(_stack.frame), dump]);
        });
    } @catch (NSException *e) {
        dbg([NSString stringWithFormat:@"PANEL ERR: %@ — %@", e.name, e.reason]);
    }
}

- (void)eloSlide:(UISlider *)s {
    int i = (int)roundf(s.value); s.value = i;
    NSInteger e = activeEloForIndex(i);
    _eloValue.text = [NSString stringWithFormat:@"%ld", (long)e];
    _eloWarnIcon.hidden = !(!gUseMaia && e > 1500);
    int eloCnt = 0; const NSInteger *eloLvls = activeEloLevels(&eloCnt);
    _eloTier.text = gUseMaia
        ? [NSString stringWithFormat:@"%@ · tuned for Maia (%ld–%ld)", eloTierName(e), (long)eloLvls[0], (long)eloLvls[eloCnt - 1]]
        : eloTierName(e);
}
- (void)eloDone:(UISlider *)s {
    gElo = activeEloForIndex((int)roundf(s.value));
    savePrefs(); invalidatePositionCache();
    dbg([NSString stringWithFormat:@"ELO set to %ld (%@)", (long)gElo, gUseMaia ? @"maia" : @"stockfish"]);
    if (!gUseMaia && gElo > 1500) {
        UIAlertController *w = [UIAlertController alertControllerWithTitle:@"Ban Risk"
            message:@"Playing above ~1500 strength is much easier for Chess.com's fair-play system to detect and greatly increases your ban risk. Lower ELO is safer."
            preferredStyle:UIAlertControllerStyleAlert];
        [w addAction:[UIAlertAction actionWithTitle:@"I understand" style:UIAlertActionStyleDestructive handler:nil]];
        UIViewController *vc = self.window.rootViewController;
        if (vc && !vc.presentedViewController) [vc presentViewController:w animated:YES completion:nil];
    }
}
- (void)evalSeg:(UISegmentedControl *)s {
    gShowWinPct = (s.selectedSegmentIndex == 1);
    savePrefs();
    redrawArrows();
    if (gHasEval) {
        int dc = effectiveDisplayColor();
        if (gBarIsMate) {
            int mUs = (dc == 1) ? -gBarMateWhite : gBarMateWhite;
            updateFloatBtn([NSString stringWithFormat:@"M%d", abs(mUs)]);
        } else {
            double evUs = (dc == 1) ? -gBarWhiteEval : gBarWhiteEval;
            updateFloatBtn(formatEvalLabel(evUs, NO, 0));
        }
    }
}
- (void)arrSeg:(UISegmentedControl *)s { gArrowCount = s.selectedSegmentIndex + 1; savePrefs(); invalidatePositionCache(); }
- (void)thickSeg:(UISegmentedControl *)s {
    gArrowThick = s.selectedSegmentIndex == 0 ? 0.7 : (s.selectedSegmentIndex == 2 ? 1.4 : 1.0);
    savePrefs(); redrawArrows();
}
- (void)swEvalBar:(UISwitch *)s {
    gShowEvalBar = s.on; savePrefs();
    if (!gShowEvalBar) removeEvalBar(); else updateEvalBar();
    dbg([NSString stringWithFormat:@"eval bar: %@", gShowEvalBar ? @"ON" : @"OFF"]);
}
- (void)opSlide:(UISlider *)s {
    gArrowAlpha = s.value; savePrefs(); redrawArrows();
    _opValue.text = [NSString stringWithFormat:@"%d%%", (int)round(s.value * 100)];
}
- (void)swAnalysis:(UISwitch *)s { gTrackQuality = s.on; savePrefs(); if (!s.on) resetAccuracy(); [self populate]; }
- (void)swLabels:(UISwitch *)s { gShowEvalLabels = s.on; savePrefs(); redrawArrows(); }
- (void)swColor:(UISwitch *)s { gArrowEvalColor = s.on; savePrefs(); redrawArrows(); }
- (void)swStalemateGuard:(UISwitch *)s {
    gStalemateGuard = s.on;
    savePrefs();
    if (!gStalemateGuard) clearStalemateLayers();
    else refreshBoardOverlays(gDrawBoard ?: gBoardView, gActiveFen);
}
- (void)swDrawMode:(UISwitch *)s {
    setDrawModeEnabled(s.on);
    if (s.on) {
        [self animateOut];
        showQualityToast(@"Draw Mode On", CH_ACCENT, @"pencil.tip");
    }
}
- (void)drawLinesTap {
    BOOL next = !gDrawMode;
    setDrawModeEnabled(next);
    if (next) {
        [self animateOut];
        showQualityToast(@"Draw Mode On", CH_ACCENT, @"pencil.tip");
    } else {
        [self populate];
    }
}
- (void)assistPieceTap:(UIButton *)btn {
    gAssistPiece = btn.tag;
    savePrefs();
    clearArrow();
    invalidatePositionCache();
    [self populate];
    if (gEnabled && gActiveFen.length) {
        int stm = fenSideToMove(gActiveFen);
        if (stm >= 0 && shouldAssistSide(stm)) {
            dispatch_async(dispatch_get_main_queue(), ^{ fetchMove(gActiveFen); });
        }
    }
}
- (void)assistSeg:(UISegmentedControl *)s {
    gAssistSide = s.selectedSegmentIndex;
    savePrefs();
    clearArrow();
    invalidatePositionCache();
    [self populate];
    if (gEnabled && gActiveFen.length) {
        int stm = fenSideToMove(gActiveFen);
        if (stm >= 0 && shouldAssistSide(stm)) {
            dispatch_async(dispatch_get_main_queue(), ^{ fetchMove(gActiveFen); });
        }
    }
}
- (void)engSeg:(UISegmentedControl *)s {
    gUseMaia = (s.selectedSegmentIndex == 1);
    clampGeloToActiveRange();
    savePrefs(); invalidatePositionCache();
    if (gUseMaia) ensureMaiaLoaded();
    dbg([NSString stringWithFormat:@"engine: %@ — strength range %@", gUseMaia ? @"MAIA" : @"SF18",
         gUseMaia ? @"600–2900 (human-like)" : @"400–3500"]);
    [self populate];
}
- (void)swAutoPlay:(UISwitch *)s {
    gAutoPlay = s.on; savePrefs();
    dbg([NSString stringWithFormat:@"Auto play: %@", gAutoPlay ? @"ON" : @"OFF"]);
    if (!gAutoPlay) gLastAutoPlayed = nil;
}
- (void)swAutoJitter:(UISwitch *)s {
    gAutoPlayJitterEnabled = s.on;
    savePrefs();
}
- (void)swAutoSecondBest:(UISwitch *)s {
    gAutoPlaySecondBest = s.on;
    savePrefs();
}
- (void)apDelaySlide:(UISlider *)s {
    double v = round(s.value * 10.0) / 10.0; s.value = v;
    _apDelayValue.text = [NSString stringWithFormat:@"%.1fs", v];
}
- (void)apDelayDone:(UISlider *)s {
    gAutoPlayDelay = round(s.value * 10.0) / 10.0;
    savePrefs();
    dbg([NSString stringWithFormat:@"Auto play delay: %.1fs", gAutoPlayDelay]);
}
- (void)apJitterSlide:(UISlider *)s {
    double v = round(s.value * 10.0) / 10.0; s.value = v;
    _apJitterValue.text = [NSString stringWithFormat:@"±%.1fs", v];
}
- (void)apJitterDone:(UISlider *)s {
    gAutoPlayJitterRange = round(s.value * 10.0) / 10.0;
    if (gAutoPlayJitterRange < 0) gAutoPlayJitterRange = 0;
    if (gAutoPlayJitterRange > 2.0) gAutoPlayJitterRange = 2.0;
    savePrefs();
}
- (void)apSecondPctSlide:(UISlider *)s {
    NSInteger v = (NSInteger)lround(s.value);
    if (v < 0) v = 0;
    if (v > 50) v = 50;
    s.value = (float)v;
    _apSecondPctValue.text = [NSString stringWithFormat:@"%ld%%", (long)v];
}
- (void)apSecondPctDone:(UISlider *)s {
    NSInteger v = (NSInteger)lround(s.value);
    if (v < 0) v = 0;
    if (v > 50) v = 50;
    gAutoPlaySecondBestPct = v;
    savePrefs();
}
- (void)pgnTap {
    NSString *pgn = buildPGN();
    if (!pgn.length) {
        showQualityToast(@"No game moves yet", [UIColor systemOrangeColor], @"exclamationmark.circle.fill");
        return;
    }
    [UIPasteboard generalPasteboard].string = pgn;
    showQualityToast(@"PGN Copied", CH_ACCENT, @"doc.text.fill");
}
- (void)copyFenTap {
    NSString *fen = gLastFen ?: gActiveFen;
    if (!fen.length) {
        showQualityToast(@"No position yet", [UIColor systemOrangeColor], @"exclamationmark.circle.fill");
        return;
    }
    [UIPasteboard generalPasteboard].string = fen;
    showQualityToast(@"FEN Copied", CH_ACCENT, @"doc.on.doc.fill");
    dbg([NSString stringWithFormat:@"copied FEN: %@", fen]);
}
- (void)preferredTap {
    gArrowCount   = 3;
    gArrowAlpha   = 0.3;
    gShowWinPct   = YES;
    gArrowThick   = 0.7;
    gUseMaia      = YES;
    gAutoPlay     = NO;
    gAutoPlayJitterEnabled = NO;
    gAutoPlayJitterRange = 1.0;
    gAutoPlaySecondBest = NO;
    gAutoPlaySecondBestPct = 10;
    gElo          = 1000;
    invalidatePositionCache();
    gLastAutoPlayed = nil;
    savePrefs();
    ensureMaiaLoaded();
    resetAccuracy();
    dbg(@"preset: preferred (ban-safe) applied");
    showQualityToast(@"Ban-Safe Preset", CH_ACCENT, @"checkmark.shield.fill");
    [self populate];
}
- (void)enableTap {
    gEnabled = !gEnabled;
    savePrefs();
    if (!gEnabled) {
        clearArrow();
        removeEvalBar();
        updateFloatBtn(nil);
        refreshBoardOverlays(gDrawBoard ?: gBoardView, gActiveFen);
    } else {
        clearStalemateLayers();
        invalidatePositionCache();
    }
    [self populate];
}
- (void)debugTap {
    [self animateOut];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.32 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ showDebugLog(); });
}
- (void)closeTap { [self animateOut]; }

- (void)animateIn {
    [self layoutIfNeeded];
    CGFloat h = _card.frame.size.height > 0 ? _card.frame.size.height : 420;
    _card.transform = CGAffineTransformMakeTranslation(0, h);
    [UIView animateWithDuration:0.34 delay:0 usingSpringWithDamping:0.9 initialSpringVelocity:0 options:0 animations:^{
        _card.transform = CGAffineTransformIdentity;
        self.backgroundColor = [[UIColor blackColor] colorWithAlphaComponent:0.45];
    } completion:nil];
}
- (void)animateOut {
    CGFloat h = _card.frame.size.height > 0 ? _card.frame.size.height : 420;
    [UIView animateWithDuration:0.26 animations:^{
        _card.transform = CGAffineTransformMakeTranslation(0, h);
        self.backgroundColor = [UIColor clearColor];
    } completion:^(BOOL f) {
        [self removeFromSuperview];
        if (!gMenuWin.rootViewController.presentedViewController && gMenuWin.rootViewController.view.subviews.count == 0) {
            gMenuWin.hidden = YES;
            [findAppMainWindow() makeKeyWindow];
        }
    }];
}
@end

static void showSettingsMenu(void) {
    dispatch_async(dispatch_get_main_queue(), ^{ [CHSettingsPanel show]; });
}

static void updateFloatBtn(NSString *text) {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!gFloatBtn) return;
        BOOL hasText = text.length > 0;
        if (hasText) {
            [gFloatBtn setImage:nil forState:UIControlStateNormal];
            [gFloatBtn setTitle:text forState:UIControlStateNormal];
        } else {
            [gFloatBtn setTitle:nil forState:UIControlStateNormal];
            [gFloatBtn setImage:chSymbol(@"crown.fill", 17, UIImageSymbolWeightSemibold) forState:UIControlStateNormal];
            gFloatBtn.tintColor = [UIColor whiteColor];
        }

        CGFloat w = (hasText && text.length > 2) ? 56 : 40;
        CGFloat h = 32;
        CGRect f = gFloatBtn.frame;
        CGFloat containerW = gFloatBtn.superview ? gFloatBtn.superview.bounds.size.width : [UIScreen mainScreen].bounds.size.width;
        CGFloat nx = MIN(f.origin.x, MAX(8.0, containerW - w - 8.0));
        if (nx < 8.0) nx = 8.0;
        gFloatBtn.frame = CGRectMake(nx, f.origin.y, w, h);
        gFloatBtn.titleLabel.font = (hasText && text.length > 2)
            ? [UIFont boldSystemFontOfSize:13]
            : [UIFont systemFontOfSize:16 weight:UIFontWeightSemibold];
    });
}

static void showQualityToast(NSString *text, UIColor *color, NSString *symbolName) {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!gFloatBtn || !gBtnWin) return;
        UIView *host = gBtnWin.rootViewController ? gBtnWin.rootViewController.view : gBtnWin;

        UIView *toast = [[UIView alloc] init];
        toast.backgroundColor = [(color ?: [UIColor darkGrayColor]) colorWithAlphaComponent:0.92];
        toast.layer.cornerRadius = 9;
        toast.clipsToBounds = YES;

        UIImage *sym = chSymbol(symbolName, 12, UIImageSymbolWeightBold);
        UILabel *lbl = [[UILabel alloc] init];
        lbl.text = text;
        lbl.font = [UIFont boldSystemFontOfSize:13];
        lbl.textColor = [UIColor whiteColor];
        [lbl sizeToFit];

        CGFloat padX = 10, gap = sym ? 5.0 : 0.0, iconW = sym ? 14.0 : 0.0;
        CGFloat w = padX * 2 + iconW + gap + lbl.bounds.size.width;
        CGFloat h = 26;
        if (sym) {
            UIImageView *iv = [[UIImageView alloc] initWithImage:sym];
            iv.tintColor = [UIColor whiteColor];
            iv.contentMode = UIViewContentModeScaleAspectFit;
            iv.frame = CGRectMake(padX, (h - 14.0) * 0.5, iconW, 14.0);
            [toast addSubview:iv];
        }
        lbl.frame = CGRectMake(padX + iconW + gap, 0, lbl.bounds.size.width, h);
        [toast addSubview:lbl];

        CGPoint c = gFloatBtn.center;
        CGFloat maxW = host.bounds.size.width > 0 ? host.bounds.size.width : [UIScreen mainScreen].bounds.size.width;
        CGFloat tx = MIN(MAX(8.0, c.x - w / 2.0), MAX(8.0, maxW - w - 8.0));
        CGFloat ty = (c.y - 40.0 >= 24.0) ? (c.y - 40.0) : (c.y + gFloatBtn.bounds.size.height * 0.5 + 8.0);
        toast.frame = CGRectMake(tx, ty, w, h);
        toast.alpha = 0;
        [host addSubview:toast];
        [UIView animateWithDuration:0.2 animations:^{ toast.alpha = 1; }];
        [UIView animateWithDuration:0.3 delay:1.6 options:0
            animations:^{ toast.alpha = 0; }
            completion:^(BOOL fin) { [toast removeFromSuperview]; }];
    });
}

static BOOL isBoardOnScreen(UIView *v) {
    if (!v) return NO;
    UIWindow *w = v.window;
    if (!w) return NO;
    if (v.hidden || v.alpha < 0.05) return NO;
    UIView *a = v.superview;
    for (int g = 0; a && g < 40; g++) {
        if (a.hidden || a.alpha < 0.05) return NO;
        a = a.superview;
    }
    CGRect inWin = [v convertRect:v.bounds toView:nil];
    CGRect inter = CGRectIntersection(inWin, w.bounds);
    if (CGRectIsNull(inter)) return NO;
    CGFloat ownArea = v.bounds.size.width * v.bounds.size.height;
    if (ownArea <= 1) return NO;
    CGFloat visArea = inter.size.width * inter.size.height;
    return (visArea / ownArea) > 0.5;
}

#pragma mark - Eval Bar (horizontal, above board)

static NSMutableArray *gEvalBarLayers = nil;
static __weak UIView *gEvalBarBoard = nil;
static CGRect gEvalBarRect = CGRectZero;
static double gEvalBarFrac = -1;
static NSString *gEvalBarText = nil;

static void removeEvalBar(void) {
    for (CALayer *l in gEvalBarLayers) [l removeFromSuperlayer];
    [gEvalBarLayers removeAllObjects];
    gEvalBarBoard = nil;
    gEvalBarRect = CGRectZero;
    gEvalBarFrac = -1;
    gEvalBarText = nil;
}

static void updateEvalBar(void) {
    UIView *board = gDrawBoard ?: gBoardView ?: gBotBoard;
    if (!gEnabled || !gShowEvalBar || !gBarHave || !board || !board.window || !isBoardOnScreen(board)) {
        removeEvalBar();
        return;
    }

    CGFloat barH = 16;
    CGRect bF = board.bounds;
    if (bF.size.width < 60) { removeEvalBar(); return; }
    BOOL masked = board.layer.masksToBounds;

    // horizontal bar sitting above the board, raised by an extra bar-height so
    // it never touches the top rank; falls back to an overlay pinned inside
    // the top edge if the board clips its own layer
    CGRect bar = CGRectMake(2, masked ? 3 : -(barH * 2 + 6), bF.size.width - 4, barH);

    double frac = 0.5;
    NSString *txt;
    if (gBarIsMate) {
        BOOL whiteMates = gBarMateWhite > 0;
        frac = whiteMates ? 0.95 : 0.05;
        txt = [NSString stringWithFormat:@"%@M%d", whiteMates ? @"" : @"-", abs(gBarMateWhite)];
    } else {
        double wp = evalToWinPct(gBarWhiteEval, NO, 0);
        frac = MIN(0.97, MAX(0.03, wp / 100.0));
        txt = [NSString stringWithFormat:@"%+.1f", gBarWhiteEval];
    }

    if (gEvalBarBoard == board &&
        gEvalBarLayers.count == 3 &&
        ((CALayer *)gEvalBarLayers.firstObject).superlayer == board.layer &&
        CGRectEqualToRect(gEvalBarRect, bar) &&
        fabs(gEvalBarFrac - frac) < 0.001 &&
        [gEvalBarText isEqualToString:txt]) {
        return;
    }

    removeEvalBar();
    UIColor *txtColor = frac >= 0.5 ? UIColor.blackColor : UIColor.whiteColor;

    if (!gEvalBarLayers) gEvalBarLayers = [NSMutableArray array];

    CALayer *bg = [CALayer layer];
    bg.frame = bar;
    bg.backgroundColor = [UIColor colorWithWhite:0.13 alpha:0.94].CGColor;
    bg.cornerRadius = 4;
    bg.zPosition = 10005;

    CALayer *fill = [CALayer layer];
    fill.frame = CGRectMake(1, 1, MAX(2, (bar.size.width - 2) * frac), barH - 2);
    fill.backgroundColor = [UIColor whiteColor].CGColor;
    fill.cornerRadius = 3;
    fill.zPosition = 10006;

    CATextLayer *tl = [CATextLayer layer];
    tl.frame = bar;
    tl.string = txt;
    tl.fontSize = 11;
    tl.alignmentMode = kCAAlignmentCenter;
    tl.foregroundColor = txtColor.CGColor;
    tl.contentsScale = [UIScreen mainScreen].scale;
    tl.zPosition = 10007;

    [board.layer addSublayer:bg];
    [board.layer addSublayer:fill];
    [board.layer addSublayer:tl];
    [gEvalBarLayers addObjectsFromArray:@[bg, fill, tl]];
    gEvalBarBoard = board;
    gEvalBarRect = bar;
    gEvalBarFrac = frac;
    gEvalBarText = [txt copy];
}

static void parseFenToLocalBoard(NSString *fen, char outBoard[64]) {
    memset(outBoard, ' ', 64);
    if (!fen.length) return;
    NSString *placement = [[fen componentsSeparatedByString:@" "] firstObject];
    int sq = 56;
    for (NSUInteger i = 0; i < placement.length; i++) {
        unichar c = [placement characterAtIndex:i];
        if (c == '/') { sq -= 16; }
        else if (c >= '1' && c <= '8') { sq += (c - '0'); }
        else { if (sq >= 0 && sq < 64) outBoard[sq] = (char)c; sq++; }
    }
}

static int detectFlippedViaCoordinateLabels(UIView *board) {
    if (!board || CGRectIsEmpty(board.bounds)) return -1;
    CGRect bBounds = board.bounds;
    CGFloat w = bBounds.size.width, h = bBounds.size.height;
    if (w < 40 || h < 40) return -1;

    NSMutableArray<UIView *> *roots = [NSMutableArray arrayWithObject:board];
    if (board.superview) [roots addObject:board.superview];
    NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithArray:roots];
    int visited = 0;
    while (queue.count && visited < 180) {
        UIView *v = [queue firstObject];
        [queue removeObjectAtIndex:0];
        visited++;
        if (v.hidden || v.alpha < 0.05) continue;
        if ([v isKindOfClass:[UILabel class]]) {
            NSString *txt = [[(UILabel *)v text] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            if (txt.length == 1) {
                CGRect r = [v convertRect:v.bounds toView:board];
                CGFloat cx = CGRectGetMidX(r), cy = CGRectGetMidY(r);
                if (cx >= -24 && cx <= w + 24 && cy >= -24 && cy <= h + 24) {
                    if ([txt isEqualToString:@"1"]) {
                        if (cy < h * 0.35) return 1;
                        if (cy > h * 0.65) return 0;
                    } else if ([txt isEqualToString:@"8"]) {
                        if (cy > h * 0.65) return 1;
                        if (cy < h * 0.35) return 0;
                    } else if ([txt isEqualToString:@"h"]) {
                        if (cx < w * 0.35) return 1;
                        if (cx > w * 0.65) return 0;
                    } else if ([txt isEqualToString:@"a"]) {
                        if (cx > w * 0.65) return 1;
                        if (cx < w * 0.35) return 0;
                    }
                }
            }
        }
        for (UIView *sub in v.subviews) {
            if (queue.count < 180) [queue addObject:sub];
        }
    }
    return -1;
}

static int detectFlippedViaPieceLayout(UIView *board, NSString *fen) {
    if (!board || !fen.length || CGRectIsEmpty(board.bounds)) return -1;
    CGFloat w = board.bounds.size.width, h = board.bounds.size.height;
    if (w < 40 || h < 40) return -1;
    CGFloat sqW = w / 8.0, sqH = h / 8.0;

    char refBoard[64];
    parseFenToLocalBoard(fen, refBoard);

    int normMatch = 0, flipMatch = 0, sampled = 0;
    NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:board];
    int visited = 0;
    while (queue.count && visited < 220) {
        UIView *v = [queue firstObject];
        [queue removeObjectAtIndex:0];
        visited++;
        if (v != board && (v.hidden || v.alpha < 0.2)) continue;

        BOOL checked = NO;
        NSString *clsName = NSStringFromClass([v class]);
        if ([clsName containsString:@"PieceView"]) {
            const void *pvp = (__bridge const void *)v;
            size_t pvAlloc = malloc_size(pvp);
            if (pvAlloc > 0) {
                const uint8_t *pb = (const uint8_t *)pvp;
                Ivar pieceIv = class_getInstanceVariable([v class], "piece");
                ptrdiff_t pieceOff = pieceIv ? ivar_getOffset(pieceIv) : 512;
                if (pieceOff >= 0 && (size_t)(pieceOff + 17) <= pvAlloc) {
                    uint8_t color = *(pb + pieceOff + 0);
                    uint8_t type  = *(pb + pieceOff + 16);
                    if ((color == 1 || color == 2) && type >= 1 && type <= 6) {
                        static const char kLetters[] = "PNBRQK";
                        char expected = kLetters[type - 1];
                        if (color == 2) expected = (char)(expected + 32);
                        CGRect f = [v convertRect:v.bounds toView:board];
                        int col = (int)floor(CGRectGetMidX(f) / sqW);
                        int row = (int)floor(CGRectGetMidY(f) / sqH);
                        if (col >= 0 && col < 8 && row >= 0 && row < 8) {
                            int sqNorm = (7 - row) * 8 + col;
                            int sqFlip = row * 8 + (7 - col);
                            if (refBoard[sqNorm] == expected) normMatch++;
                            if (refBoard[sqFlip] == expected) flipMatch++;
                            sampled++;
                            checked = YES;
                        }
                    }
                }
            }
        }
        if (!checked) {
            NSString *al = nil;
            @try { al = v.accessibilityLabel; } @catch (NSException *e) {}
            if (al.length >= 7 && ([al hasPrefix:@"White "] || [al hasPrefix:@"Black "])) {
                BOOL isW = [al hasPrefix:@"White "];
                char pc = 0;
                if ([al containsString:@"Pawn"]) pc = 'P';
                else if ([al containsString:@"Knight"]) pc = 'N';
                else if ([al containsString:@"Bishop"]) pc = 'B';
                else if ([al containsString:@"Rook"]) pc = 'R';
                else if ([al containsString:@"Queen"]) pc = 'Q';
                else if ([al containsString:@"King"]) pc = 'K';
                if (pc) {
                    if (!isW) pc = (char)(pc + 32);
                    CGRect f = [v convertRect:v.bounds toView:board];
                    int col = (int)floor(CGRectGetMidX(f) / sqW);
                    int row = (int)floor(CGRectGetMidY(f) / sqH);
                    if (col >= 0 && col < 8 && row >= 0 && row < 8) {
                        int sqNorm = (7 - row) * 8 + col;
                        int sqFlip = row * 8 + (7 - col);
                        if (refBoard[sqNorm] == pc) normMatch++;
                        if (refBoard[sqFlip] == pc) flipMatch++;
                        sampled++;
                    }
                }
            }
        }
        for (UIView *sub in v.subviews) {
            if (queue.count < 220) [queue addObject:sub];
        }
    }
    if (sampled >= 2) {
        if (flipMatch > normMatch + 1) return 1;
        if (normMatch > flipMatch + 1) return 0;
    }
    return -1;
}

static int detectFlippedObjC(id obj) {
    if (!obj) return -1;
    NSArray *sels = @[@"isFlipped", @"flipped", @"isBoardFlipped", @"boardFlipped", @"isBlackAtBottom", @"blackAtBottom"];
    for (NSString *sn in sels) {
        SEL flipSel = NSSelectorFromString(sn);
        if ([obj respondsToSelector:flipSel]) {
            typedef BOOL (*BoolGetter)(id, SEL);
            return ((BoolGetter)objc_msgSend)(obj, flipSel) ? 1 : 0;
        }
    }
    const void *ptr = (__bridge const void *)obj;
    size_t alloc = malloc_size(ptr);
    if (alloc > 0) {
        const char *ivarNames[] = {"_flipped", "isFlipped", "flipped", "_isFlipped", "boardFlipped"};
        for (int i = 0; i < 5; i++) {
            Ivar ivar = class_getInstanceVariable([obj class], ivarNames[i]);
            if (!ivar) continue;
            ptrdiff_t offset = ivar_getOffset(ivar);
            if (offset >= 0 && (size_t)offset < alloc) {
                return (*((const uint8_t *)ptr + offset) & 1) ? 1 : 0;
            }
        }
    }
    return -1;
}

static BOOL detectBoardFlipped(UIView *board) {
    if (gForcedFlip >= 0) return gForcedFlip ? YES : NO;
    if (!board) return NO;
    @try {
        int r = detectFlippedObjC(board);
        if (r >= 0) return r ? YES : NO;

        if (gBoardView && gBoardView != board) {
            r = detectFlippedObjC(gBoardView);
            if (r >= 0) return r ? YES : NO;
        }

        UIView *anc = board.superview;
        for (int i = 0; i < 3 && anc; i++) {
            r = detectFlippedObjC(anc);
            if (r >= 0) return r ? YES : NO;
            anc = anc.superview;
        }

        UIResponder *resp = [board nextResponder];
        NSArray *subProps = @[@"viewModel", @"gameController", @"chessGameController", @"boardOwner", @"presenter", @"interactor"];
        for (int d = 0; d < 10 && resp; d++) {
            r = detectFlippedObjC(resp);
            if (r >= 0) return r ? YES : NO;
            for (NSString *sp in subProps) {
                SEL ps = NSSelectorFromString(sp);
                if ([resp respondsToSelector:ps]) {
                    id sub = ((id (*)(id, SEL))objc_msgSend)(resp, ps);
                    r = detectFlippedObjC(sub);
                    if (r >= 0) return r ? YES : NO;
                }
            }
            resp = [resp nextResponder];
        }

        int lblFlip = detectFlippedViaCoordinateLabels(board);
        if (lblFlip >= 0) return lblFlip ? YES : NO;

        int pieceFlip = detectFlippedViaPieceLayout(board, gActiveFen);
        if (pieceFlip >= 0) return pieceFlip ? YES : NO;

        // Check if piecesOverlayView itself has a 180-degree rotation transform while board does not
        for (UIView *sub in board.subviews) {
            CGAffineTransform t = sub.transform;
            if (t.a < -0.5 && t.d < -0.5) return YES;
        }
    } @catch (NSException *e) {
        dbg([NSString stringWithFormat:@"flip detect err: %@", e.reason]);
    }
    return NO;
}

#pragma mark - Draw Mode & Endgame Stalemate Guard

static NSMutableArray<NSMutableDictionary *> *gUserArrows = nil;
static NSMutableArray<NSMutableDictionary *> *gUserHighlights = nil;
static NSMutableArray<CALayer *> *gUserDrawLayers = nil;
static __weak UIView *gUserDrawBoard = nil;
static BOOL gUserDrawFlipped = NO;
static CGRect gUserDrawBounds = CGRectZero;
static BOOL gUserDrawDirty = NO;

static NSMutableArray<CALayer *> *gStalemateLayers = nil;
static __weak UIView *gStalemateBoard = nil;
static NSString *gStalemateFen = nil;
static int gStalemateColor = -1;
static BOOL gStalemateFlipped = NO;
static CGRect gStalemateBounds = CGRectZero;

static UIColor *drawPaletteColor(NSInteger idx) {
    switch (idx) {
        case 1:  return [UIColor colorWithRed:0.36 green:0.78 blue:0.38 alpha:1.0]; // Green
        case 2:  return [UIColor colorWithRed:0.92 green:0.28 blue:0.26 alpha:1.0]; // Red
        case 3:  return [UIColor colorWithRed:0.22 green:0.60 blue:0.94 alpha:1.0]; // Blue
        default: return [UIColor colorWithRed:0.98 green:0.62 blue:0.12 alpha:1.0]; // Orange
    }
}

static int squareAtPoint(CGPoint pt, CGRect bounds, BOOL flipped) {
    if (bounds.size.width <= 0 || bounds.size.height <= 0) return -1;
    int col = (int)floor(pt.x / (bounds.size.width / 8.0));
    int row = (int)floor(pt.y / (bounds.size.height / 8.0));
    if (col < 0) col = 0; if (col > 7) col = 7;
    if (row < 0) row = 0; if (row > 7) row = 7;
    int file = flipped ? (7 - col) : col;
    int rank = flipped ? row : (7 - row);
    return rank * 8 + file;
}

static CGRect rectForSquare(int sq, CGRect bounds, BOOL flipped) {
    int file = sq % 8;
    int rank = sq / 8;
    CGFloat sqW = bounds.size.width / 8.0;
    CGFloat sqH = bounds.size.height / 8.0;
    CGFloat x = (flipped ? (7 - file) : file) * sqW;
    CGFloat y = (flipped ? rank : (7 - rank)) * sqH;
    return CGRectMake(x, y, sqW, sqH);
}

static void renderUserDrawingsOnBoard(UIView *board, BOOL force) {
    if (!board || !board.window || CGRectIsEmpty(board.bounds)) return;
    BOOL flipped = detectBoardFlipped(board);
    BOOL hasAny = (gUserArrows.count > 0 || gUserHighlights.count > 0);
    if (!hasAny) {
        for (CALayer *l in gUserDrawLayers) [l removeFromSuperlayer];
        [gUserDrawLayers removeAllObjects];
        gUserDrawBoard = nil;
        gUserDrawDirty = NO;
        return;
    }
    CALayer *first = gUserDrawLayers.firstObject;
    if (!force && !gUserDrawDirty && first && first.superlayer == board.layer &&
        gUserDrawBoard == board && gUserDrawFlipped == flipped &&
        CGRectEqualToRect(gUserDrawBounds, board.bounds)) {
        return;
    }

    if (!gUserDrawLayers) gUserDrawLayers = [NSMutableArray array];
    for (CALayer *l in gUserDrawLayers) [l removeFromSuperlayer];
    [gUserDrawLayers removeAllObjects];

    CGRect bounds = board.bounds;
    CGFloat sqSize = bounds.size.width / 8.0;

    [CATransaction begin];
    [CATransaction setDisableActions:YES];

    for (NSDictionary *hl in gUserHighlights) {
        int sq = [hl[@"sq"] intValue];
        NSInteger cIdx = [hl[@"color"] integerValue];
        if (sq < 0 || sq > 63) continue;
        CALayer *tile = [CALayer layer];
        tile.frame = rectForSquare(sq, bounds, flipped);
        tile.backgroundColor = [drawPaletteColor(cIdx) colorWithAlphaComponent:0.45].CGColor;
        tile.zPosition = 9993;
        [board.layer addSublayer:tile];
        [gUserDrawLayers addObject:tile];
    }

    for (NSDictionary *arr in gUserArrows) {
        int fromSq = [arr[@"from"] intValue];
        int toSq = [arr[@"to"] intValue];
        NSInteger cIdx = [arr[@"color"] integerValue];
        if (fromSq < 0 || fromSq > 63 || toSq < 0 || toSq > 63 || fromSq == toSq) continue;
        UIBezierPath *path = buildMoveArrowPath(fromSq, toSq, bounds, flipped,
                                                sqSize * 0.42, sqSize * 0.60, sqSize * 0.22);
        if (!path) continue;
        UIColor *col = drawPaletteColor(cIdx);
        CAShapeLayer *sl = [CAShapeLayer layer];
        sl.path = path.CGPath;
        sl.fillColor = [col colorWithAlphaComponent:0.82].CGColor;
        sl.strokeColor = [UIColor colorWithWhite:0.08 alpha:0.45].CGColor;
        sl.lineWidth = 1.25;
        sl.zPosition = 9994;
        [board.layer addSublayer:sl];
        [gUserDrawLayers addObject:sl];
    }

    [CATransaction commit];
    gUserDrawBoard = board;
    gUserDrawFlipped = flipped;
    gUserDrawBounds = bounds;
    gUserDrawDirty = NO;
}

@interface CHDrawOverlayView : UIView {
    int _dragStartSq;
    int _dragCurSq;
    BOOL _isDragging;
    CAShapeLayer *_previewLayer;
}
@end

@implementation CHDrawOverlayView
- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.backgroundColor = [UIColor clearColor];
        self.opaque = NO;
        self.multipleTouchEnabled = NO;
        self.exclusiveTouch = YES;
        _dragStartSq = -1;
        _dragCurSq = -1;
        _previewLayer = [CAShapeLayer layer];
        _previewLayer.zPosition = 9995;
        [self.layer addSublayer:_previewLayer];
    }
    return self;
}
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    if (!gDrawMode) return nil;
    return [super hitTest:point withEvent:event];
}
- (void)updatePreview {
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    if (!_isDragging || _dragStartSq < 0 || _dragCurSq < 0 || _dragStartSq == _dragCurSq || !self.superview) {
        _previewLayer.path = nil;
        [CATransaction commit];
        return;
    }
    BOOL flipped = detectBoardFlipped(self.superview);
    CGFloat sqSize = self.bounds.size.width / 8.0;
    UIBezierPath *path = buildMoveArrowPath(_dragStartSq, _dragCurSq, self.bounds, flipped,
                                            sqSize * 0.42, sqSize * 0.60, sqSize * 0.22);
    _previewLayer.path = path ? path.CGPath : nil;
    _previewLayer.fillColor = [drawPaletteColor(gDrawColorIdx) colorWithAlphaComponent:0.65].CGColor;
    _previewLayer.strokeColor = [UIColor colorWithWhite:0.08 alpha:0.35].CGColor;
    _previewLayer.lineWidth = 1.25;
    [CATransaction commit];
}
- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    if (!gDrawMode || !self.superview) return;
    UITouch *t = [touches anyObject];
    CGPoint pt = [t locationInView:self];
    BOOL flipped = detectBoardFlipped(self.superview);
    _dragStartSq = squareAtPoint(pt, self.bounds, flipped);
    _dragCurSq = _dragStartSq;
    _isDragging = (_dragStartSq >= 0);
    [self updatePreview];
}
- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    if (!_isDragging || !self.superview) return;
    UITouch *t = [touches anyObject];
    CGPoint pt = [t locationInView:self];
    BOOL flipped = detectBoardFlipped(self.superview);
    int sq = squareAtPoint(pt, self.bounds, flipped);
    if (sq >= 0 && sq != _dragCurSq) {
        _dragCurSq = sq;
        [self updatePreview];
    }
}
- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    if (!_isDragging) return;
    int startSq = _dragStartSq;
    int endSq = _dragCurSq;
    _isDragging = NO;
    _dragStartSq = -1;
    _dragCurSq = -1;
    [self updatePreview];
    if (startSq < 0 || endSq < 0 || !self.superview) return;

    if (!gUserArrows) gUserArrows = [NSMutableArray array];
    if (!gUserHighlights) gUserHighlights = [NSMutableArray array];

    if (startSq == endSq) {
        NSInteger found = NSNotFound;
        for (NSUInteger i = 0; i < gUserHighlights.count; i++) {
            if ([gUserHighlights[i][@"sq"] intValue] == startSq) { found = (NSInteger)i; break; }
        }
        if (found != NSNotFound) {
            if ([gUserHighlights[found][@"color"] integerValue] == gDrawColorIdx)
                [gUserHighlights removeObjectAtIndex:found];
            else
                gUserHighlights[found][@"color"] = @(gDrawColorIdx);
        } else {
            [gUserHighlights addObject:[@{@"sq": @(startSq), @"color": @(gDrawColorIdx), @"kind": @"hl"} mutableCopy]];
        }
    } else {
        NSInteger found = NSNotFound;
        for (NSUInteger i = 0; i < gUserArrows.count; i++) {
            if ([gUserArrows[i][@"from"] intValue] == startSq &&
                [gUserArrows[i][@"to"] intValue] == endSq) { found = (NSInteger)i; break; }
        }
        if (found != NSNotFound) {
            if ([gUserArrows[found][@"color"] integerValue] == gDrawColorIdx)
                [gUserArrows removeObjectAtIndex:found];
            else
                gUserArrows[found][@"color"] = @(gDrawColorIdx);
        } else {
            [gUserArrows addObject:[@{@"from": @(startSq), @"to": @(endSq), @"color": @(gDrawColorIdx), @"kind": @"arr"} mutableCopy]];
        }
    }
    gUserDrawDirty = YES;
    renderUserDrawingsOnBoard(self.superview, YES);
}
- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    _isDragging = NO;
    _dragStartSq = -1;
    _dragCurSq = -1;
    [self updatePreview];
}
@end

static CHDrawOverlayView *gDrawOverlay = nil;
static NSMutableArray<UIButton *> *gDrawColorBtns = nil;

@interface CHDrawToolbarHandler : NSObject
+ (void)colorTap:(UIButton *)btn;
+ (void)undoTap;
+ (void)clearTap;
+ (void)doneTap;
+ (void)pan:(UIPanGestureRecognizer *)pan;
@end

static void refreshDrawColorButtons(void) {
    for (NSUInteger i = 0; i < gDrawColorBtns.count; i++) {
        UIButton *b = gDrawColorBtns[i];
        BOOL sel = ((NSInteger)i == gDrawColorIdx);
        b.layer.borderWidth = sel ? 2.5 : 1.0;
        b.layer.borderColor = sel ? [UIColor whiteColor].CGColor : [UIColor colorWithWhite:1 alpha:0.3].CGColor;
        b.transform = sel ? CGAffineTransformMakeScale(1.12, 1.12) : CGAffineTransformIdentity;
    }
}

@implementation CHDrawToolbarHandler
+ (void)colorTap:(UIButton *)btn {
    gDrawColorIdx = btn.tag;
    refreshDrawColorButtons();
}
+ (void)undoTap {
    if (gUserArrows.count > 0) {
        [gUserArrows removeLastObject];
    } else if (gUserHighlights.count > 0) {
        [gUserHighlights removeLastObject];
    }
    gUserDrawDirty = YES;
    UIView *b = gDrawBoard ?: gBoardView;
    if (b) renderUserDrawingsOnBoard(b, YES);
}
+ (void)clearTap {
    [gUserArrows removeAllObjects];
    [gUserHighlights removeAllObjects];
    gUserDrawDirty = YES;
    UIView *b = gDrawBoard ?: gBoardView;
    if (b) renderUserDrawingsOnBoard(b, YES);
}
+ (void)doneTap {
    setDrawModeEnabled(NO);
}
+ (void)pan:(UIPanGestureRecognizer *)pan {
    UIView *bar = pan.view;
    UIView *container = bar.superview;
    if (!bar || !container) return;
    CGPoint tr = [pan translationInView:container];
    CGFloat hw = bar.bounds.size.width * 0.5;
    CGFloat hh = bar.bounds.size.height * 0.5;
    CGFloat minX = hw + 8.0, maxX = MAX(minX, container.bounds.size.width - hw - 8.0);
    CGFloat minY = hh + 24.0, maxY = MAX(minY, container.bounds.size.height - hh - 24.0);
    bar.center = CGPointMake(MIN(maxX, MAX(minX, bar.center.x + tr.x)),
                             MIN(maxY, MAX(minY, bar.center.y + tr.y)));
    [pan setTranslation:CGPointZero inView:container];
}
@end

static void ensureDrawToolbarVisible(BOOL visible) {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!visible) {
            if (gDrawToolbarWin) gDrawToolbarWin.hidden = YES;
            return;
        }
        if (!gDrawToolbarWin) {
            UIWindowScene *activeScene = nil;
            if (@available(iOS 13, *)) {
                for (UIScene *sc in [UIApplication sharedApplication].connectedScenes) {
                    if (sc.activationState == UISceneActivationStateForegroundActive &&
                        [sc isKindOfClass:[UIWindowScene class]]) {
                        activeScene = (UIWindowScene *)sc;
                        break;
                    }
                }
            }
            if (@available(iOS 13, *)) {
                if (activeScene) gDrawToolbarWin = [[UIWindow alloc] initWithWindowScene:activeScene];
            }
            if (!gDrawToolbarWin) gDrawToolbarWin = [[UIWindow alloc] initWithFrame:[UIScreen mainScreen].bounds];
            gDrawToolbarWin.windowLevel = UIWindowLevelAlert + 2;
            gDrawToolbarWin.backgroundColor = [UIColor clearColor];
            gDrawToolbarWin.rootViewController = [[UIViewController alloc] init];
            gDrawToolbarWin.rootViewController.view.backgroundColor = [UIColor clearColor];

            CGFloat barW = 282, barH = 44;
            CGFloat sw = gDrawToolbarWin.bounds.size.width > 0 ? gDrawToolbarWin.bounds.size.width : [UIScreen mainScreen].bounds.size.width;
            CGFloat sh = gDrawToolbarWin.bounds.size.height > 0 ? gDrawToolbarWin.bounds.size.height : [UIScreen mainScreen].bounds.size.height;
            UIView *bar = [[UIView alloc] initWithFrame:CGRectMake((sw - barW) * 0.5, MAX(48.0, sh * 0.10), barW, barH)];
            bar.backgroundColor = [UIColor colorWithRed:0.12 green:0.13 blue:0.15 alpha:0.92];
            bar.layer.cornerRadius = 14;
            bar.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.16].CGColor;
            bar.layer.borderWidth = 1;
            bar.layer.shadowColor = [UIColor blackColor].CGColor;
            bar.layer.shadowOpacity = 0.35;
            bar.layer.shadowRadius = 8;
            bar.layer.shadowOffset = CGSizeMake(0, 3);

            UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:[CHDrawToolbarHandler class] action:@selector(pan:)];
            [bar addGestureRecognizer:pan];

            gDrawColorBtns = [NSMutableArray array];
            CGFloat x = 10;
            for (NSInteger i = 0; i < 4; i++) {
                UIButton *cb = [UIButton buttonWithType:UIButtonTypeCustom];
                cb.frame = CGRectMake(x, 10, 24, 24);
                cb.layer.cornerRadius = 12;
                cb.backgroundColor = drawPaletteColor(i);
                cb.tag = i;
                [cb addTarget:[CHDrawToolbarHandler class] action:@selector(colorTap:) forControlEvents:UIControlEventTouchUpInside];
                [bar addSubview:cb];
                [gDrawColorBtns addObject:cb];
                x += 31;
            }

            UIView *div = [[UIView alloc] initWithFrame:CGRectMake(x + 2, 10, 1, 24)];
            div.backgroundColor = [UIColor colorWithWhite:1 alpha:0.15];
            [bar addSubview:div];
            x += 10;

            UIButton *undoBtn = [UIButton buttonWithType:UIButtonTypeSystem];
            undoBtn.frame = CGRectMake(x, 6, 34, 32);
            [undoBtn setImage:chSymbol(@"arrow.uturn.backward", 15, UIImageSymbolWeightSemibold) forState:UIControlStateNormal];
            undoBtn.tintColor = [UIColor whiteColor];
            [undoBtn addTarget:[CHDrawToolbarHandler class] action:@selector(undoTap) forControlEvents:UIControlEventTouchUpInside];
            [bar addSubview:undoBtn];
            x += 36;

            UIButton *clearBtn = [UIButton buttonWithType:UIButtonTypeSystem];
            clearBtn.frame = CGRectMake(x, 6, 34, 32);
            [clearBtn setImage:chSymbol(@"trash", 15, UIImageSymbolWeightSemibold) forState:UIControlStateNormal];
            clearBtn.tintColor = [UIColor systemRedColor];
            [clearBtn addTarget:[CHDrawToolbarHandler class] action:@selector(clearTap) forControlEvents:UIControlEventTouchUpInside];
            [bar addSubview:clearBtn];
            x += 40;

            UIButton *doneBtn = [UIButton buttonWithType:UIButtonTypeSystem];
            doneBtn.frame = CGRectMake(x, 7, barW - x - 8, 30);
            doneBtn.backgroundColor = CH_ACCENT;
            doneBtn.layer.cornerRadius = 9;
            [doneBtn setTitle:@"Done" forState:UIControlStateNormal];
            [doneBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
            doneBtn.titleLabel.font = [UIFont boldSystemFontOfSize:13];
            [doneBtn addTarget:[CHDrawToolbarHandler class] action:@selector(doneTap) forControlEvents:UIControlEventTouchUpInside];
            [bar addSubview:doneBtn];

            [gDrawToolbarWin.rootViewController.view addSubview:bar];
            gDrawToolbarView = bar;
        }
        refreshDrawColorButtons();
        gDrawToolbarWin.hidden = NO;
    });
}

static void syncDrawOverlayOnBoard(UIView *board) {
    if (!board || !board.window || CGRectIsEmpty(board.bounds)) return;
    if (!gDrawMode) {
        if (gDrawOverlay) {
            gDrawOverlay.userInteractionEnabled = NO;
            gDrawOverlay.hidden = YES;
        }
        return;
    }
    if (!gDrawOverlay) {
        gDrawOverlay = [[CHDrawOverlayView alloc] initWithFrame:board.bounds];
        gDrawOverlay.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    }
    if (gDrawOverlay.superview != board) {
        [gDrawOverlay removeFromSuperview];
        gDrawOverlay.frame = board.bounds;
        [board addSubview:gDrawOverlay];
    } else if (!CGRectEqualToRect(gDrawOverlay.frame, board.bounds)) {
        gDrawOverlay.frame = board.bounds;
    }
    gDrawOverlay.hidden = NO;
    gDrawOverlay.userInteractionEnabled = YES;
    [board bringSubviewToFront:gDrawOverlay];
}

static void setDrawModeEnabled(BOOL enabled) {
    gDrawMode = enabled;
    ensureDrawToolbarVisible(enabled);
    UIView *b = gDrawBoard ?: gBoardView;
    if (!b && enabled) {
        for (UIWindow *win in [UIApplication sharedApplication].windows) {
            if (win == gBtnWin || win == gMenuWin || win == gDrawToolbarWin || win.hidden) continue;
            UIView *found = findBoardArea(win, 0);
            if (found) { gBoardView = found; gDrawBoard = found; b = found; break; }
        }
    }
    if (b) syncDrawOverlayOnBoard(b);
}

static void clearStalemateLayers(void) {
    if (gStalemateLayers) {
        for (CALayer *l in gStalemateLayers) [l removeFromSuperlayer];
        [gStalemateLayers removeAllObjects];
    }
    gStalemateBoard = nil;
    gStalemateFen = nil;
    gStalemateColor = -1;
    gStalemateBounds = CGRectZero;
}

static int resolveStalemateEndgameColor(NSString *fen) {
    if (!fen.length) return -1;
    NSString *place = [[fen componentsSeparatedByString:@" "] firstObject];
    int wk = 0, bk = 0, wOther = 0, bOther = 0;
    for (NSUInteger i = 0; i < place.length; i++) {
        unichar ch = [place characterAtIndex:i];
        if (ch == 'K') wk++;
        else if (ch == 'k') bk++;
        else if (ch == 'P' || ch == 'N' || ch == 'B' || ch == 'R' || ch == 'Q') wOther++;
        else if (ch == 'p' || ch == 'n' || ch == 'b' || ch == 'r' || ch == 'q') bOther++;
    }
    if (wk != 1 || bk != 1) return -1;

    if (gMyColor == 0) return (bOther == 0 && wOther > 0) ? 0 : -1;
    if (gMyColor == 1) return (wOther == 0 && bOther > 0) ? 1 : -1;

    if (gAssistSide == 1) return (bOther == 0 && wOther > 0) ? 0 : -1;
    if (gAssistSide == 2) return (wOther == 0 && bOther > 0) ? 1 : -1;

    if (bOther == 0 && wOther > 0) return 0;
    if (wOther == 0 && bOther > 0) return 1;
    return -1;
}

static void updateStalemateGuardOnBoard(UIView *board, NSString *fen) {
    if (gEnabled || !gStalemateGuard || !board || !board.window || !isBoardOnScreen(board) || CGRectIsEmpty(board.bounds)) {
        clearStalemateLayers();
        return;
    }
    int myCol = resolveStalemateEndgameColor(fen);
    if (myCol < 0) {
        clearStalemateLayers();
        return;
    }
    BOOL flipped = detectBoardFlipped(board);
    CALayer *first = gStalemateLayers.firstObject;
    if (first && first.superlayer == board.layer &&
        gStalemateBoard == board &&
        gStalemateColor == myCol &&
        gStalemateFlipped == flipped &&
        [gStalemateFen isEqualToString:fen] &&
        CGRectEqualToRect(gStalemateBounds, board.bounds)) {
        return;
    }

    uint8_t seen64[64];
    memset(seen64, 0, sizeof(seen64));
    if (!StockfishSeenSquares([fen UTF8String], myCol, seen64)) {
        clearStalemateLayers();
        return;
    }

    clearStalemateLayers();
    if (!gStalemateLayers) gStalemateLayers = [NSMutableArray array];

    UIBezierPath *combined = [UIBezierPath bezierPath];
    CGRect bounds = board.bounds;
    int count = 0;
    for (int sq = 0; sq < 64; sq++) {
        if (!seen64[sq]) continue;
        CGRect r = CGRectInset(rectForSquare(sq, bounds, flipped), 1.0, 1.0);
        [combined appendPath:[UIBezierPath bezierPathWithRect:r]];
        count++;
    }
    if (count == 0) return;

    CAShapeLayer *layer = [CAShapeLayer layer];
    layer.path = combined.CGPath;
    layer.fillColor = [[UIColor systemRedColor] colorWithAlphaComponent:0.26].CGColor;
    layer.strokeColor = [[UIColor systemRedColor] colorWithAlphaComponent:0.50].CGColor;
    layer.lineWidth = 1.0;
    layer.zPosition = 9990;
    [board.layer addSublayer:layer];
    [gStalemateLayers addObject:layer];

    gStalemateBoard = board;
    gStalemateFen = [fen copy];
    gStalemateColor = myCol;
    gStalemateFlipped = flipped;
    gStalemateBounds = bounds;
}

static void refreshBoardOverlays(UIView *board, NSString *fen) {
    if (!board || !board.window) return;
    if (gEnabled) {
        clearStalemateLayers();
        reassertArrow(board);
        updateEvalBar();
    } else {
        updateStalemateGuardOnBoard(board, fen);
    }
    syncDrawOverlayOnBoard(board);
    renderUserDrawingsOnBoard(board, NO);
}

#pragma mark - Auto Play (synthetic touches)

static void setMyColor(NSInteger c, NSString *src) {
    if (gMyColor != c) {
        dbg([NSString stringWithFormat:@"COLOR %ld -> %ld  (%@)", (long)gMyColor, (long)c, src]);
    }
    gMyColor = c;
}

static int fenSideToMove(NSString *fen) {
    NSArray *parts = [fen componentsSeparatedByString:@" "];
    if (parts.count < 2) return -1;
    NSString *f = [parts[1] lowercaseString];
    if ([f isEqualToString:@"b"]) return 1;
    if ([f isEqualToString:@"w"]) return 0;
    return -1;
}


static NSMutableArray *gFakeTouches = nil;

static NSMutableSet *sDumpedClasses = nil;

static void dumpMoveSelectors(id obj, NSString *tag) {
    if (!obj) return;
    Class c = object_getClass(obj);
    if (!c) return;
    if (!sDumpedClasses) sDumpedClasses = [NSMutableSet set];
    NSString *key = [tag stringByAppendingString:NSStringFromClass(c)];
    if ([sDumpedClasses containsObject:key]) return;
    [sDumpedClasses addObject:key];

    NSArray *keywords = @[@"move", @"play", @"tap", @"touch", @"piece",
                          @"select", @"square", @"drag", @"click", @"perform"];
    unsigned int n = 0;
    Method *methods = class_copyMethodList(c, &n);
    if (methods) {
        NSMutableArray *hits = [NSMutableArray array];
        for (unsigned int i = 0; i < n && hits.count < 50; i++) {
            NSString *name = NSStringFromSelector(method_getName(methods[i]));
            NSString *lower = name.lowercaseString;
            for (NSString *k in keywords) {
                if ([lower containsString:k]) { [hits addObject:name]; break; }
            }
        }
        free(methods);
        if (hits.count)
            dbg([NSString stringWithFormat:@"DUMP[%@] %@ (%lu): %@", tag, NSStringFromClass(c),
                 (unsigned long)hits.count, [hits componentsJoinedByString:@", "]]);
    }

    Class meta = object_getClass(c);
    unsigned int cn = 0;
    Method *cmethods = class_copyMethodList(meta, &cn);
    if (cmethods) {
        NSMutableArray *hits = [NSMutableArray array];
        for (unsigned int i = 0; i < cn && hits.count < 30; i++) {
            NSString *name = NSStringFromSelector(method_getName(cmethods[i]));
            NSString *lower = name.lowercaseString;
            for (NSString *k in keywords) {
                if ([lower containsString:k]) { [hits addObject:name]; break; }
            }
        }
        free(cmethods);
        if (hits.count)
            dbg([NSString stringWithFormat:@"DUMP[%@] +(%@): %@", tag,
                 NSStringFromClass(c), [hits componentsJoinedByString:@", "]]);
    }
}

static UITouch *chAcquireFakeTouch(void) {
    if (!gFakeTouches) gFakeTouches = [NSMutableArray array];
    UITouch *t = gFakeTouches.firstObject;
    if (!t) {
        t = [[UITouch alloc] init];
        [gFakeTouches addObject:t];
    }
    return t;
}

static void chSetKvc(id obj, NSString *key, id val) {
    @try {
        [obj setValue:val forKey:key];
    } @catch (NSException *e) {
        static NSMutableSet *sWarnedKeys = nil;
        if (!sWarnedKeys) sWarnedKeys = [NSMutableSet set];
        if (![sWarnedKeys containsObject:key]) {
            [sWarnedKeys addObject:key];
            dbg([NSString stringWithFormat:@"autoplay: UITouch key '%@' unsupported, skipped", key]);
        }
    }
}

static UIView *chFakeTouchFire(CGPoint ptInWin, UIWindow *win, UITouchPhase phase, UIView *existingTarget) {
    @try {
        UITouch *touch = chAcquireFakeTouch();
        chSetKvc(touch, @"_phase", @(phase));
        chSetKvc(touch, @"_locationInWindow", [NSValue valueWithCGPoint:ptInWin]);
        chSetKvc(touch, @"_tapCount", @1);
        chSetKvc(touch, @"_timestamp", @(NSDate.date.timeIntervalSince1970));
        chSetKvc(touch, @"_window", win);

        UIView *target = existingTarget ?: ([win hitTest:ptInWin withEvent:nil] ?: win);
        chSetKvc(touch, @"_view", target);

        static UIEvent *sCarrierEvent = nil;
        static dispatch_once_t once;
        dispatch_once(&once, ^{ sCarrierEvent = [[UIEvent alloc] init]; });

        NSSet *touches = [NSSet setWithObject:touch];
        switch (phase) {
            case UITouchPhaseBegan:
                [target touchesBegan:touches withEvent:sCarrierEvent];
                break;
            case UITouchPhaseMoved:
                [target touchesMoved:touches withEvent:sCarrierEvent];
                break;
            case UITouchPhaseCancelled:
                [target touchesCancelled:touches withEvent:sCarrierEvent];
                break;
            default:
                [target touchesEnded:touches withEvent:sCarrierEvent];
                break;
        }
        return target;
    } @catch (NSException *e) {
        dbg([NSString stringWithFormat:@"autoplay touch err: %@", e.reason]);
        return nil;
    }
}

static BOOL playMoveOnBoard(NSString *uci, NSString *fenSnap, UIView *preferredBoard) {
    if (!gEnabled || !gAutoPlay) return NO;
    if (![fenSnap isEqualToString:gLastFen]) return NO;

    UIView *board = preferredBoard;
    if (!board || !board.window || !isBoardOnScreen(board)) {
        board = gDrawBoard ?: gBoardView ?: gBotBoard;
    }
    if (!board || !board.window || !isBoardOnScreen(board)) { dbg(@"autoplay: no board"); return NO; }

    int fromSq = 0, toSq = 0;
    if (!parseMoveUCI(uci, &fromSq, &toSq)) { dbg(@"autoplay: bad move"); return NO; }

    BOOL flipped = detectBoardFlipped(board);
    CGRect winRect = [board convertRect:board.bounds toView:nil];
    UIWindow *win = board.window;

    CGPoint fromLocal = squareToPoint(fromSq, board.bounds, flipped);
    CGPoint toLocal   = squareToPoint(toSq,   board.bounds, flipped);
    CGPoint fromWin = CGPointMake(winRect.origin.x + fromLocal.x, winRect.origin.y + fromLocal.y);
    CGPoint toWin   = CGPointMake(winRect.origin.x + toLocal.x,   winRect.origin.y + toLocal.y);

    BOOL promo = uci.length > 4;
    CGPoint promoWin = CGPointZero;
    if (promo) {
        int mover = fenSideToMove(fenSnap);
        if (mover < 0) mover = gSide;
        int qSq = (mover == 1) ? toSq + 8 : toSq - 8;
        if (qSq < 0 || qSq > 63) qSq = toSq;
        CGPoint qLocal = squareToPoint(qSq, board.bounds, flipped);
        promoWin = CGPointMake(winRect.origin.x + qLocal.x, winRect.origin.y + qLocal.y);
    }

    dbg([NSString stringWithFormat:@"autoplay: %@", uci]);
    showQualityToast(@"Auto Play", CH_ACCENT, @"play.circle.fill");

    UIView *t1 = chFakeTouchFire(fromWin, win, UITouchPhaseBegan, nil);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.03 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        chFakeTouchFire(fromWin, win, UITouchPhaseEnded, t1);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.09 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if (!gEnabled || !gAutoPlay || board.window != win) return;
            UIView *t2 = chFakeTouchFire(toWin, win, UITouchPhaseBegan, nil);
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.03 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                chFakeTouchFire(toWin, win, UITouchPhaseEnded, t2);
                if (promo) {
                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.18 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                        if (!gEnabled || !gAutoPlay || board.window != win) return;
                        UIView *t3 = chFakeTouchFire(promoWin, win, UITouchPhaseBegan, nil);
                        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.03 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                            chFakeTouchFire(promoWin, win, UITouchPhaseEnded, t3);
                        });
                    });
                }
            });
        });
    });
    return YES;
}

static void scheduleAutoPlayAttempt(NSString *chosen, NSString *fenSnap, int snapSide,
                                    UIView *preferredBoard, double delay, int retries) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        if (!gAutoPlay || !gEnabled) return;
        if (![fenSnap isEqualToString:gLastFen]) return;
        if ([fenSnap isEqualToString:gLastAutoPlayed]) return;
        if (gMyColor < 0 || snapSide != gMyColor) return;
        if (playMoveOnBoard(chosen, fenSnap, preferredBoard)) {
            gLastAutoPlayed = [fenSnap copy];
            return;
        }
        if (retries + 1 < 15) {
            scheduleAutoPlayAttempt(chosen, fenSnap, snapSide, preferredBoard, 0.12, retries + 1);
        }
    });
}

static void tryAutoPlay(NSString *bestmove, NSString *altMove, NSString *fenSnap, UIView *preferredBoard) {
    if (!gAutoPlay || !gEnabled) return;
    if (gPuzzleCtx) return;
    if (bestmove.length < 4) return;
    if (!fenSnap.length || [fenSnap isEqualToString:gLastAutoPlayed]) return;

    if (gMyColor < 0) { dbg(@"autoplay: color unknown, skip"); return; }
    int snapSide = fenSideToMove(fenSnap);
    if (snapSide < 0 || snapSide != gMyColor) { dbg(@"autoplay: not our turn, skip"); return; }

    NSString *chosen = bestmove;
    if (gAutoPlaySecondBest && altMove.length >= 4 && ![altMove isEqualToString:bestmove]) {
        uint32_t chance = (uint32_t)MAX(0, MIN(100, (int)gAutoPlaySecondBestPct));
        if (chance > 0 && arc4random_uniform(100) < chance) chosen = altMove;
    }

    double delay = gAutoPlayDelay;
    if (gAutoPlayJitterEnabled && gAutoPlayJitterRange > 0.0) {
        double r = gAutoPlayJitterRange;
        double jit = ((double)arc4random_uniform(2001) / 1000.0 - 1.0) * r;
        delay += jit;
    }
    if (delay < 0.0) delay = 0.0;
    if (delay > 6.0) delay = 6.0;

    scheduleAutoPlayAttempt(chosen, fenSnap, snapSide, preferredBoard, delay, 0);
}

static void applyEngineResult(NSString *bestmove, BOOL bmIsMate, int bmMateWhite, double bmRawWhite,
                              NSArray *extraMoves, BOOL posIsMate, int posMateWhite,
                              double posRawWhite, UIView *drawBoard) {
    if (!gEnabled) return;

    int dispColor = effectiveDisplayColor();
    double evalForUs = (dispColor == 1) ? -posRawWhite : posRawWhite;
    int mateIn = (dispColor == 1) ? -posMateWhite : posMateWhite;

    double bmEvalForUs = (dispColor == 1) ? -bmRawWhite : bmRawWhite;
    int bmMateIn = (dispColor == 1) ? -bmMateWhite : bmMateWhite;

    gLastEval = posIsMate ? (mateIn > 0 ? 999 : -999) : evalForUs;
    gHasEval = YES;

    // eval bar data (white perspective)
    gBarWhiteEval = posRawWhite;
    gBarIsMate = posIsMate;
    gBarMateWhite = posIsMate ? posMateWhite : 0;
    gBarHave = YES;

    NSString *evalStr = @"";
    NSString *btnText = nil;
    if (posIsMate) {
        evalStr = [NSString stringWithFormat:@" M%d", abs(mateIn)];
        btnText = [NSString stringWithFormat:@"M%d", abs(mateIn)];
    } else if (gShowWinPct) {
        double wp = evalToWinPct(evalForUs, NO, 0);
        evalStr = [NSString stringWithFormat:@" %.0f%%", wp];
        btnText = [NSString stringWithFormat:@"%.0f%%", wp];
    } else {
        evalStr = [NSString stringWithFormat:@" %+.1f", evalForUs];
        btnText = [NSString stringWithFormat:@"%+.1f", evalForUs];
    }

    dbg([NSString stringWithFormat:@"suggest: %@%@", bestmove, evalStr]);
    updateFloatBtn(btnText);

    UIView *board = drawBoard;
    NSString *altMove = nil;
    if (extraMoves.count > 0) {
        NSDictionary *c = extraMoves.firstObject;
        if ([c isKindOfClass:[NSDictionary class]]) altMove = c[@"move"];
    }
    if (!board || !board.window) board = gDrawBoard ?: gBoardView;
    if (board) {
        BOOL flipped = detectBoardFlipped(board);
        double arrowEval = bmIsMate ? (bmMateIn > 0 ? 99 : -99) : bmEvalForUs;
        NSMutableArray *arrows = [NSMutableArray array];
        [arrows addObject:@{@"move": bestmove, @"eval": @(arrowEval), @"rank": @0,
                            @"label": formatEvalLabel(bmEvalForUs, bmIsMate, bmMateIn),
                            @"rawEvalUs": @(bmEvalForUs), @"isMate": @(bmIsMate), @"mateIn": @(bmMateIn)}];
        int rank = 1;
        for (NSDictionary *c in extraMoves) {
            if (rank >= gArrowCount) break;
            NSMutableDictionary *entry = [c mutableCopy];
            entry[@"eval"] = @(arrowEval);
            entry[@"rank"] = @(rank);
            [arrows addObject:entry];
            rank++;
        }
        drawArrowsOnBoard(arrows, board, flipped);
        updateEvalBar();
    } else {
        dbg(@"no board ref for arrow");
    }
    tryAutoPlay(bestmove, altMove, gLastFen, board);
}

static BOOL fenHasBothKings(NSString *fen) {
    NSString *place = [[fen componentsSeparatedByString:@" "] firstObject];
    int K = 0, k = 0;
    for (NSUInteger i = 0; i < place.length; i++) {
        unichar c = [place characterAtIndex:i];
        if (c == 'K') K++; else if (c == 'k') k++;
    }
    return K == 1 && k == 1;
}

static NSArray<NSString *> *maiaCandidatePaths(void) {
    NSMutableArray *c = [@[
        @"/var/jb/Library/Application Support/Chess/maia3_5m.mlpackage",
        @"/Library/Application Support/Chess/maia3_5m.mlpackage",
    ] mutableCopy];
    NSString *res = [[NSBundle mainBundle] resourcePath];
    if (res) {
        [c addObject:[res stringByAppendingPathComponent:@"maia3_5m.mlpackage"]];
        [c addObject:[res stringByAppendingPathComponent:@"Chess/maia3_5m.mlpackage"]];
    }
    // resolve the real jailbreak root via /private/preboot if /var/jb is unreadable from the app sandbox
    @try {
        NSArray *uuids = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:@"/private/preboot" error:nil];
        for (NSString *uuid in uuids) {
            NSString *base = [@"/private/preboot/" stringByAppendingString:uuid];
            NSArray *subs = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:base error:nil];
            for (NSString *s in subs) {
                if (![s hasPrefix:@"jb-"]) continue;
                [c addObject:[[base stringByAppendingPathComponent:s]
                    stringByAppendingPathComponent:@"Library/Application Support/Chess/maia3_5m.mlpackage"]];
            }
        }
    } @catch (NSException *e) {}
    return c;
}

static BOOL sMaiaRetryDone = NO;

static BOOL isInitialStartFEN(NSString *fen) {
    if (!fen.length) return NO;
    return [fen hasPrefix:@"rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w "];
}

static void ensureMaiaLoaded(void) {
    if (MaiaAvailable()) return;
    if (sMaiaRetryDone) return;
    sMaiaRetryDone = YES;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        for (NSString *c in maiaCandidatePaths()) {
            if ([[NSFileManager defaultManager] fileExistsAtPath:c]) {
                BOOL ok = MaiaLoad([c UTF8String]);
                dbg([NSString stringWithFormat:@"maia retry load %@: %@", ok ? @"OK" : @"FAIL", c]);
                if (ok) return;
            }
        }
        // filesystem lookup failed (sandboxed app can't see /var/jb) — use the model embedded in our dylib
        BOOL ok = MaiaLoadEmbedded();
        dbg([NSString stringWithFormat:@"maia embedded load: %@", ok ? @"OK" : @"FAIL"]);
    });
}

// SAN for one UCI move in the given position: board state gives piece/capture,
// Stockfish legal-move enumeration handles disambiguation.
static NSString *sanForMove(NSString *fen, NSString *uci) {
    parseFEN(fen);
    int from = 0, to = 0;
    if (!parseMoveUCI(uci, &from, &to)) return nil;
    if (from < 0 || from > 63 || to < 0 || to > 63) return nil;
    char piece = gBoard[from];
    if (piece == ' ') return nil;
    char up = (char)toupper((unsigned char)piece);

    if (up == 'K' && abs((to % 8) - (from % 8)) == 2)
        return (to % 8 == 6) ? @"O-O" : @"O-O-O";

    BOOL isPawn = (up == 'P');
    BOOL capture = (gBoard[to] != ' ');
    if (!capture && isPawn && to == gEp) capture = YES;

    NSMutableString *san = [NSMutableString string];
    if (!isPawn) [san appendFormat:@"%c", up];
    else if (capture) [san appendFormat:@"%c", 'a' + (from % 8)];

    if (!isPawn && up != 'K') {
        char buf[256 * 6];
        int n = StockfishLegalMoves([fen UTF8String], buf, 256);
        BOOL anyOther = NO, sameFile = NO, sameRank = NO;
        for (int i = 0; i < n; i++) {
            NSString *m = [NSString stringWithFormat:@"%s", buf + i * 6];
            int f2 = 0, t2 = 0;
            if (!parseMoveUCI(m, &f2, &t2)) continue;
            if (f2 == from || t2 != to) continue;
            if (gBoard[f2] != piece) continue;
            anyOther = YES;
            if ((f2 % 8) == (from % 8)) sameFile = YES;
            if ((f2 / 8) == (from / 8)) sameRank = YES;
        }
        if (anyOther) {
            if (!sameFile)      [san appendFormat:@"%c", 'a' + (from % 8)];
            else if (!sameRank) [san appendFormat:@"%c", '1' + (from / 8)];
            else                [san appendFormat:@"%c%c", 'a' + (from % 8), '1' + (from / 8)];
        }
    }

    if (capture) [san appendString:@"x"];
    [san appendFormat:@"%c%c", 'a' + (to % 8), '1' + (to / 8)];
    char promo = (uci.length > 4) ? (char)toupper([uci characterAtIndex:4]) : 0;
    if (promo) [san appendFormat:@"=%c", promo];
    return san;
}

static NSString *buildPGN(void) {
    if (!gUciSeq.length || !gPgnStartFen.length) return nil;

    NSArray *tokens = [gUciSeq componentsSeparatedByString:@" "];
    NSMutableArray *sans = [NSMutableArray array];

    parseFEN(gPgnStartFen);
    NSInteger moveNo = gFull;
    BOOL blackFirst = (gSide == 1);

    for (NSString *tok in tokens) {
        if (tok.length < 4) continue;
        NSString *fen = generateFEN();
        NSString *san = sanForMove(fen, tok);
        if (!san.length) return nil;
        [sans addObject:san];
        int from = 0, to = 0;
        parseMoveUCI(tok, &from, &to);
        char promo = (tok.length > 4) ? (char)tolower([tok characterAtIndex:4]) : 0;
        applyMove(from, to, promo);
    }
    if (!sans.count) return nil;

    NSMutableString *body = [NSMutableString string];
    NSInteger n = moveNo;
    if (!blackFirst) {
        for (NSUInteger i = 0; i < sans.count; i += 2) {
            [body appendFormat:@"%@%@. %@", body.length ? @" " : @"", @(n++), sans[i]];
            if (i + 1 < sans.count) [body appendFormat:@" %@", sans[i + 1]];
        }
    } else {
        [body appendFormat:@"%ld... %@", (long)n, sans[0]];
        for (NSUInteger i = 1; i < sans.count; i += 2) {
            [body appendFormat:@" %ld. %@", ++n, sans[i]];
            if (i + 1 < sans.count) [body appendFormat:@" %@", sans[i + 1]];
        }
    }

    NSDateFormatter *df = [[NSDateFormatter alloc] init];
    df.dateFormat = @"yyyy.MM.dd";

    NSMutableString *pgn = [NSMutableString string];
    [pgn appendFormat:
        @"[Event \"Chess Assistant\"]\n"
         "[Site \"?\"]\n"
         "[Date \"%@\"]\n"
         "[Round \"?\"]\n"
         "[White \"?\"]\n"
         "[Black \"?\"]\n"
         "[Result \"*\"]\n",
        [df stringFromDate:[NSDate date]]];    NSString *startpos = @"rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1";
    if (![gPgnStartFen isEqualToString:startpos]) {
        [pgn appendFormat:@"[SetUp \"1\"]\n[FEN \"%@\"]\n", gPgnStartFen];
    }
    [pgn appendFormat:@"\n%@\n*\n", body];
    return pgn;
}

static int humanizedPickIndex(const EngineLine *lines, int count, int elo) {
    if (count < 2 || elo >= 2000) return 0;
    if (!lines[0].hasScore || lines[0].isMate) return 0;

    double T = (2000.0 - (double)elo) / 6.0;
    if (T < 1.0) return 0;
    double maxLoss = 60.0 + (2000.0 - (double)elo) * 0.60;
    if (maxLoss > 900.0) maxLoss = 900.0;

    int n = count > 8 ? 8 : count;
    double w[8]; double sum = 0;
    for (int i = 0; i < n; i++) {
        w[i] = 0;
        if (!lines[i].hasScore || lines[i].isMate) continue;
        double loss = (double)(lines[0].score - lines[i].score);
        if (loss < 0) loss = 0;
        if (loss > maxLoss) continue;
        w[i] = exp(-loss / T);
        sum += w[i];
    }
    if (sum <= 0) return 0;
    double r = ((double)arc4random_uniform(1000000) / 1000000.0) * sum;
    double acc = 0;
    for (int i = 0; i < n; i++) { acc += w[i]; if (w[i] > 0 && r <= acc) return i; }
    return 0;
}

static void fetchMove(NSString *fen) {
    if (!gEnabled || !fen.length) return;
    if ([fen isEqualToString:gLastFen]) return;
    if (!fenHasBothKings(fen)) return;
    if (!StockfishFenLegal([fen UTF8String])) { dbg(@"skip illegal pos"); return; }
    if (isInitialStartFEN(fen)) {
        gLastAutoPlayed = nil;
        if ([fen hasSuffix:@" 0 1"] && gAccCount > 0) resetAccuracy();
    }

    if (gFetching && gLastFetch && [[NSDate date] timeIntervalSinceDate:gLastFetch] > 5.0) {
        gFetching = NO;
    }
    if (gFetching) { gPendingFen = [fen copy]; return; }

    gLastFen = [fen copy];
    gFetching = YES;
    gLastFetch = [NSDate date];
    NSString *snap = [fen copy];
    uint64_t epoch = gGameEpoch;

    UIView *drawBoard = gDrawBoard ?: gBoardView;
    BOOL stmWhite = ([fen rangeOfString:@" w "].location != NSNotFound);

    char pieceFilter = assistPieceChar();
    NSString *searchMovesStr = nil;
    if (pieceFilter) {
        char localBd[64];
        parseFenToLocalBoard(fen, localBd);
        char legalBuf[256 * 6];
        int legalN = StockfishLegalMoves([fen UTF8String], legalBuf, 256);
        NSMutableArray<NSString *> *filtered = [NSMutableArray array];
        for (int i = 0; i < legalN; i++) {
            NSString *m = [NSString stringWithFormat:@"%s", legalBuf + i * 6];
            int fSq = 0, tSq = 0;
            if (!parseMoveUCI(m, &fSq, &tSq)) continue;
            char pc = localBd[fSq];
            char up = (pc >= 'a' && pc <= 'z') ? (char)(pc - 32) : pc;
            if (up == pieceFilter) [filtered addObject:m];
        }
        if (filtered.count == 0) {
            gFetching = NO;
            clearArrow();
            updateFloatBtn(@"—");
            dbg([NSString stringWithFormat:@"no legal %@ moves", assistPieceName(gAssistPiece)]);
            return;
        }
        searchMovesStr = [filtered componentsJoinedByString:@" "];
    }

    if (gUseMaia) ensureMaiaLoaded();
    if (gUseMaia && MaiaAvailable()) {
        dbg([NSString stringWithFormat:@"maia elo%ld: %@", (long)gElo,
             [fen substringToIndex:MIN(fen.length, 45)]]);
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            MaiaGoFiltered([fen UTF8String], (int)gElo, (int)gElo, pieceFilter, ^(MaiaResult r) {
                NSString *bm = r.ok ? [NSString stringWithUTF8String:r.move] : nil;
                double rawWhite = r.whiteEval;
                NSMutableArray *extras = [NSMutableArray array];
                for (int i = 1; i < r.count && i < gArrowCount; i++) {
                    [extras addObject:@{@"move": [NSString stringWithUTF8String:r.moves[i]],
                                        @"label": [NSString stringWithFormat:@"%.0f%%", r.policy[i] * 100.0],
                                        @"isPolicy": @YES}];
                }
                dispatch_async(dispatch_get_main_queue(), ^{
                    gFetching = NO;
                    if (!gEnabled) { gPendingFen = nil; return; }
                    if (gPendingFen && ![gPendingFen isEqualToString:gLastFen]) {
                        NSString *next = [gPendingFen copy];
                        gPendingFen = nil;
                        dispatch_async(dispatch_get_main_queue(), ^{ fetchMove(next); });
                    } else {
                        gPendingFen = nil;
                    }
                    if (![snap isEqualToString:gLastFen]) { dbg(@"stale resp"); return; }
                    if (!bm.length) { dbg(@"maia no move"); return; }
                    applyEngineResult(bm, NO, 0, rawWhite, extras, NO, 0, rawWhite, drawBoard);
                });
            });
        });

        if (gTrackQuality) {
            NSInteger gdepth = MAX(14, eloToDepth(gElo));
            EngineGo([fen UTF8String], (int)gdepth, 3500, 2,
                     ^(const EngineLine *lines, int count) {
                BOOL hasScore = (count > 0) ? lines[0].hasScore : NO;
                BOOL lmate = (count > 0) ? lines[0].isMate : NO;
                int  lscore = (count > 0) ? lines[0].score : 0;
                double secondWhite = 0; BOOL have2nd = NO;
                if (count >= 2 && lines[1].hasScore && !lines[1].isMate) {
                    double cp = lines[1].score / 100.0;
                    secondWhite = stmWhite ? cp : -cp;
                    have2nd = YES;
                }
                double rawWhite = 0; BOOL mate = NO;
                if (hasScore) {
                    if (lmate) mate = YES;
                    else { double cp = lscore / 100.0; rawWhite = stmWhite ? cp : -cp; }
                }
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (!gTrackQuality || epoch != gGameEpoch) return;
                    noteUserEval(snap, mate ? 0 : rawWhite, !mate && hasScore, secondWhite, have2nd);
                });
            });
        }
        return;
    }

    NSInteger depth = eloToDepth(gElo);
    dbg([NSString stringWithFormat:@"fetch d%ld: %@", (long)depth,
         [fen substringToIndex:MIN(fen.length, 45)]]);

    int multipv = gTrackQuality ? MAX((int)gArrowCount, 2) : (int)gArrowCount;
    if (gElo < 1600) multipv = MAX(multipv, 8);
    else if (gElo < 2000) multipv = MAX(multipv, 4);
    NSInteger reqElo = gElo;
    EngineGoSearchMoves([fen UTF8String], (int)depth, (int)reqElo, multipv,
                        searchMovesStr ? [searchMovesStr UTF8String] : NULL,
                        ^(const EngineLine *lines, int count) {

        int pick = 0;
        if (count > 0) {
            if (reqElo < 2000) {
                pick = humanizedPickIndex(lines, count, (int)reqElo);
            } else if (reqElo < 3190) {
                for (int i = 0; i < count; i++) {
                    if (lines[i].isEngineBest) { pick = i; break; }
                }
            }
        }
        if (pick > 0) dbg([NSString stringWithFormat:@"humanized: played #%d of %d", pick + 1, count]);
        NSString *bm = (count > 0) ? [NSString stringWithUTF8String:lines[pick].move] : nil;

        BOOL hasScore = (count > 0) ? lines[0].hasScore : NO;
        BOOL lmate = (count > 0) ? lines[0].isMate : NO;
        int  lscore = (count > 0) ? lines[0].score : 0;

        BOOL bmHasScore = (count > 0) ? lines[pick].hasScore : NO;
        BOOL bmMate = (count > 0) ? lines[pick].isMate : NO;
        int  bmScore = (count > 0) ? lines[pick].score : 0;

        NSMutableArray *rawExtras = [NSMutableArray array];
        for (int i = 0; i < count; i++) {
            if (i == pick) continue;
            NSString *mv = [NSString stringWithUTF8String:lines[i].move];
            double evWhite = 0; BOOL cm = NO; int cMateWhite = 0;
            if (lines[i].hasScore) {
                if (lines[i].isMate) { cm = YES; cMateWhite = stmWhite ? lines[i].score : -lines[i].score; }
                else { double cp = lines[i].score / 100.0; evWhite = stmWhite ? cp : -cp; }
            }
            [rawExtras addObject:@{@"move": mv, @"evWhite": @(evWhite), @"isMate": @(cm), @"mateWhite": @(cMateWhite)}];
        }

        double secondWhite = 0; BOOL have2nd = NO;
        if (count >= 2 && lines[1].hasScore && !lines[1].isMate) {
            double cp = lines[1].score / 100.0;
            secondWhite = stmWhite ? cp : -cp;
            have2nd = YES;
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            gFetching = NO;
            if (!gEnabled) { gPendingFen = nil; return; }
            if (gPendingFen && ![gPendingFen isEqualToString:gLastFen]) {
                NSString *next = [gPendingFen copy];
                gPendingFen = nil;
                dispatch_async(dispatch_get_main_queue(), ^{ fetchMove(next); });
            } else {
                gPendingFen = nil;
            }
            if (![snap isEqualToString:gLastFen]) { dbg(@"stale resp"); return; }
            if (!bm.length || [bm isEqualToString:@"(none)"]) {
                dbg(@"no bestmove"); return;
            }

            double rawWhite = 0; int mateIn = 0; BOOL mate = NO;
            if (hasScore) {
                if (lmate) { mate = YES; mateIn = stmWhite ? lscore : -lscore; }
                else { double cp = lscore / 100.0; rawWhite = stmWhite ? cp : -cp; }
            }

            double bmRawWhite = rawWhite; int bmMateWhite = mateIn; BOOL bmIsMate = mate;
            if (bmHasScore) {
                if (bmMate) { bmIsMate = YES; bmMateWhite = stmWhite ? bmScore : -bmScore; bmRawWhite = 0; }
                else { bmIsMate = NO; bmMateWhite = 0; double cp = bmScore / 100.0; bmRawWhite = stmWhite ? cp : -cp; }
            }

            NSMutableArray *extras = [NSMutableArray array];
            int dispColor = effectiveDisplayColor();
            for (NSDictionary *re in rawExtras) {
                double evWhite = [re[@"evWhite"] doubleValue];
                BOOL cm = [re[@"isMate"] boolValue];
                int cMateWhite = [re[@"mateWhite"] intValue];
                double evUs = (dispColor == 1) ? -evWhite : evWhite;
                int mateUs  = (dispColor == 1) ? -cMateWhite : cMateWhite;
                [extras addObject:@{@"move": re[@"move"],
                                    @"label": formatEvalLabel(evUs, cm, mateUs),
                                    @"rawEvalUs": @(evUs),
                                    @"isMate": @(cm),
                                    @"mateIn": @(mateUs)}];
            }

            applyEngineResult(bm, bmIsMate, bmMateWhite, bmRawWhite, extras, mate, mateIn, rawWhite, drawBoard);
            if (gTrackQuality && epoch == gGameEpoch) {
                noteUserEval(snap, mate ? 0 : rawWhite, !mate && hasScore, secondWhite, have2nd);
            }
        });
    });
}

static __weak id gEngineCtrl = nil;
static __weak id gHookedEngine = nil;

typedef struct { uint64_t w0; uint64_t w1; } RawSwiftString;

__attribute__((swiftcall))
static RawSwiftString hook_swiftGetFen(__attribute__((swift_context)) void *self);
typedef decltype(&hook_swiftGetFen) SwiftGetFenFunc;
static SwiftGetFenFunc gOrigSwiftGetFen = NULL;

typedef NSString *(* __attribute__((swiftcall)) SwiftStringBridgeFunc)(uint64_t w0, uint64_t w1);
static SwiftStringBridgeFunc gSwiftStringBridge = NULL;

static NSString *gSwiftFEN = nil;
static BOOL gSwiftHookActive = NO;

__attribute__((swiftcall))
static RawSwiftString hook_swiftGetFen(__attribute__((swift_context)) void *self) {
    RawSwiftString result = gOrigSwiftGetFen(self);
    if (gSwiftStringBridge && (gEnabled || gStalemateGuard || gDrawMode)) {
        @autoreleasepool {
            @try {
                NSString *ns = gSwiftStringBridge(result.w0, result.w1);
                if ([ns isKindOfClass:[NSString class]] && ns.length > 10
                    && [ns containsString:@"/"]) {
                    NSString *cp = [ns copy];
                    @synchronized(gSwiftLock) { gSwiftFEN = cp; }
                }
            } @catch (NSException *e) {}
        }
    }
    return result;
}

__attribute__((swiftcall))
static RawSwiftString hook_swiftGetTcn(__attribute__((swift_context)) void *self);
typedef decltype(&hook_swiftGetTcn) SwiftGetTcnFunc;
static SwiftGetTcnFunc gOrigSwiftGetTcn = NULL;
static NSString *gSwiftTCN = nil;

__attribute__((swiftcall))
static RawSwiftString hook_swiftGetTcn(__attribute__((swift_context)) void *self) {
    RawSwiftString result = gOrigSwiftGetTcn(self);
    if (gSwiftStringBridge && (gEnabled || gStalemateGuard || gDrawMode)) {
        @autoreleasepool {
            @try {
                NSString *ns = gSwiftStringBridge(result.w0, result.w1);
                if ([ns isKindOfClass:[NSString class]] && ns.length > 0) {
                    NSString *cp = [ns copy];
                    @synchronized(gSwiftLock) { gSwiftTCN = cp; }
                }
            } @catch (NSException *e) {}
        }
    }
    return result;
}

static id searchVCForEngine(UIViewController *vc, int depth) {
    if (!vc || depth > 10) return nil;
    typedef id (*IdGetter)(id, SEL);
    IdGetter getObj = (IdGetter)objc_msgSend;
    SEL fenSel = NSSelectorFromString(@"getCurrentFen");

    NSArray *props = @[@"gameController", @"chessGameController", @"engineController",
                       @"interactor", @"viewModel", @"presenter", @"boardOwner",
                       @"game", @"chessGame", @"activeGame", @"currentGame",
                       @"delegate", @"coordinator"];
    for (NSString *prop in props) {
        SEL sel = NSSelectorFromString(prop);
        if (![vc respondsToSelector:sel]) continue;
        @try {
            id val = getObj(vc, sel);
            if (!val) continue;
            if ([val respondsToSelector:fenSel]) return val;

            for (NSString *sub in props) {
                SEL subSel = NSSelectorFromString(sub);
                if ([val respondsToSelector:subSel]) {
                    @try {
                        id sv = getObj(val, subSel);
                        if (sv && [sv respondsToSelector:fenSel]) return sv;
                    } @catch (NSException *e) {}
                }
            }
        } @catch (NSException *e) {}
    }

    for (UIViewController *child in vc.childViewControllers) {
        id found = searchVCForEngine(child, depth + 1);
        if (found) return found;
    }
    if (vc.presentedViewController) {
        id found = searchVCForEngine(vc.presentedViewController, depth + 1);
        if (found) return found;
    }
    return nil;
}

static UIView *findBoardArea(UIView *view, int depth) {
    if (!view || depth > 25) return nil;
    CGFloat w = view.bounds.size.width, h = view.bounds.size.height;

    if (w > 200 && h > 200 && fabs(w - h) < w * 0.15
        && !view.hidden && view.alpha > 0.1
        && h < [UIScreen mainScreen].bounds.size.height * 0.8) {
        return view;
    }
    for (UIView *sub in view.subviews) {
        UIView *found = findBoardArea(sub, depth + 1);
        if (found) return found;
    }
    return nil;
}

static BOOL processBotBoard(UIView *board);

static id findOnlineGame(UIView *board) {
    if (!board) return nil;
    SEL encSel = NSSelectorFromString(@"encodedMoves");
    NSArray *sels = @[@"game", @"chessGame", @"currentGame", @"gameModel",
                      @"boardModel", @"chessBoardModel", @"viewModel", @"activeGame"];
    UIResponder *r = board;
    for (int d = 0; d < 16 && r; d++) {
        for (NSString *s in sels) {
            SEL sel = NSSelectorFromString(s);
            if ([r respondsToSelector:sel]) {
                @try {
                    id g = ((id (*)(id, SEL))objc_msgSend)(r, sel);
                    if (g && [g respondsToSelector:encSel]) return g;
                } @catch (NSException *e) {}
            }
        }
        r = [r nextResponder];
    }
    return nil;
}

static NSString *gLastBotPlacement = nil;
static int       gBotSide = 0;
static char      gPrevBotBoard[8][8];
static BOOL      gHavePrevBoard = NO;

static BOOL drivePuzzle(UIView *board);

static void enginePollTick(void) {
    if (!gBtnWin) setupFloatingButton();
    clampFloatingControlsToScreen();

    if (!gEnabled) {
        if (gHasEval || gArrowLayers.count || gEvalBarLayers.count) {
            clearArrow();
            removeEvalBar();
            updateFloatBtn(nil);
            gHasEval = NO;
            gBarHave = NO;
        }
        if (!gStalemateGuard && !gDrawMode && gUserArrows.count == 0 && gUserHighlights.count == 0) {
            clearStalemateLayers();
            return;
        }
    }

    if (gDrawMode && (!(gDrawBoard && isBoardOnScreen(gDrawBoard)) && !(gBoardView && isBoardOnScreen(gBoardView)))) {
        for (UIWindow *win in [UIApplication sharedApplication].windows) {
            if (win == gBtnWin || win == gMenuWin || win == gDrawToolbarWin || win.hidden) continue;
            UIView *found = findBoardArea(win, 0);
            if (found) { gBoardView = found; gDrawBoard = found; break; }
        }
    }

    if ((gHasEval || gStalemateLayers.count || gUserDrawLayers.count) &&
        !(gBotBoard  && isBoardOnScreen(gBotBoard)) &&
        !(gDrawBoard && isBoardOnScreen(gDrawBoard))) {
        clearArrow();
        removeEvalBar();
        clearStalemateLayers();
        if (gUserDrawLayers.count) {
            for (CALayer *l in gUserDrawLayers) [l removeFromSuperlayer];
            [gUserDrawLayers removeAllObjects];
            gUserDrawBoard = nil;
        }
        if (!gDrawMode) {
            [gUserArrows removeAllObjects];
            [gUserHighlights removeAllObjects];
        }
        updateFloatBtn(nil);
        gHasEval = NO;
        gBarHave = NO;
        invalidatePositionCache();
        gLastAutoPlayed = nil;
        gHavePrevBoard = NO;
        gLastBotPlacement = nil;
        gOnlineGame = nil;
        gActiveFen = nil;
        gForcedFlip = -1;
        resetAccuracy();
    }

    if (gPuzzleBoard && isBoardOnScreen(gPuzzleBoard)) {
        if (drivePuzzle(gPuzzleBoard)) return;
    }

    BOOL botMoreRecent = gBotSeen && (!gOnlineSeen ||
        [gBotSeen compare:gOnlineSeen] == NSOrderedDescending);

    if (botMoreRecent) {
        if (processBotBoard(gBotBoard)) return;
    }

    if (!gOnlineGame) gOnlineGame = findOnlineGame(gBoardView);
    if (gOnlineGame) {
        if (gOnlineDrawBoard) gDrawBoard = gOnlineDrawBoard;
        UIView *activeBoard = gDrawBoard ?: gBoardView;
        if (!activeBoard || !isBoardOnScreen(activeBoard)) {
            gOnlineGame = nil;
        } else {
            @try {
                typedef NSString *(*SG)(id, SEL);
                SEL encSel = NSSelectorFromString(@"encodedMoves");
                if ([gOnlineGame respondsToSelector:encSel]) {
                    NSString *encoded = ((SG)objc_msgSend)(gOnlineGame, encSel) ?: @"";
                    SEL iSel = NSSelectorFromString(@"initialFEN");
                    NSString *iFen = [gOnlineGame respondsToSelector:iSel]
                                      ? ((SG)objc_msgSend)(gOnlineGame, iSel) : nil;
                    if (!iFen.length) iFen = @"rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1";
                    NSString *key = [NSString stringWithFormat:@"%@|%@", iFen, encoded];
                    NSString *fen = gLastOnlineFEN;
                    if (![key isEqualToString:gLastOnlineKey] || !fen.length) {
                        if (encoded.length == 0 && gAccCount > 0) resetAccuracy();
                        fen = decodeTCNToFEN(iFen, encoded);
                        gLastOnlineKey = [key copy];
                        gLastOnlineFEN = [fen copy];
                    }
                    if (fen.length) {
                        parseFEN(fen);
                        gActiveFen = [fen copy];
                        gForcedFlip = -1;
                        refreshBoardOverlays(activeBoard, fen);
                        if (gEnabled) {
                            if (shouldAssistSide(gSide)) {
                                fetchMove(fen);
                            } else {
                                clearArrow();
                                analyzeUserMove(fen);
                            }
                        }
                    } else {
                        refreshBoardOverlays(activeBoard, gActiveFen);
                    }
                }
            } @catch (NSException *e) {}
            return;
        }
    }

    if (gSwiftHookActive) {
        NSString *sfn = nil;
        NSString *tcn = nil;
        @synchronized(gSwiftLock) {
            sfn = gSwiftFEN;
            tcn = gSwiftTCN;
        }
        NSString *resolvedFen = nil;
        if (sfn.length > 10 && [sfn containsString:@"/"]) {
            resolvedFen = sfn;
        } else if (tcn.length > 0) {
            NSString *startFEN = @"rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1";
            NSString *decoded = decodeTCNToFEN(startFEN, tcn);
            if (decoded.length > 10 && [decoded containsString:@"/"]) {
                resolvedFen = decoded;
            }
        }
        if (resolvedFen.length) {
            if (!gBoardView || ![(UIView *)gBoardView window]) {
                for (UIWindow *win in [UIApplication sharedApplication].windows) {
                    if (win == gBtnWin || win == gMenuWin || win == gDrawToolbarWin) continue;
                    UIView *board = findBoardArea(win, 0);
                    if (board) { gBoardView = board; break; }
                }
            }
            if (gBoardView && !gDrawBoard) gDrawBoard = gBoardView;
            gActiveFen = [resolvedFen copy];
            gForcedFlip = -1;
            refreshBoardOverlays(gDrawBoard ?: gBoardView, resolvedFen);

            if ([resolvedFen isEqualToString:gLastEngineFEN]) return;
            gLastEngineFEN = [resolvedFen copy];
            parseFEN(resolvedFen);

            if (!gEnabled) return;
            if (!shouldAssistSide(gSide)) {
                clearArrow();
                analyzeUserMove(resolvedFen);
                return;
            }
            dbg([NSString stringWithFormat:@"SWIFT FEN: %@",
                 [resolvedFen substringToIndex:MIN(resolvedFen.length, 55)]]);
            fetchMove(resolvedFen);
            return;
        }
        if (gDrawBoard || gBoardView) refreshBoardOverlays(gDrawBoard ?: gBoardView, gActiveFen);
        return;
    }

    if (!gEngineCtrl && gHookedEngine) {
        gEngineCtrl = gHookedEngine;
        dbg([NSString stringWithFormat:@"ENGINE: via hook %@",
             NSStringFromClass([gHookedEngine class])]);
        dumpMoveSelectors(gHookedEngine, @"engine");
    }

    if (!gEngineCtrl) {
        for (UIWindow *win in [UIApplication sharedApplication].windows) {
            if (win == gBtnWin || win == gMenuWin || win == gDrawToolbarWin) continue;
            UIViewController *root = win.rootViewController;
            if (!root) continue;
            id found = searchVCForEngine(root, 0);
            if (found) {
                gEngineCtrl = found;
                dbg([NSString stringWithFormat:@"ENGINE: found %@",
                     NSStringFromClass([found class])]);
                dumpMoveSelectors(found, @"engine");
                break;
            }
        }
        if (!gEngineCtrl) {
            if (gDrawBoard || gBoardView) refreshBoardOverlays(gDrawBoard ?: gBoardView, gActiveFen);
            return;
        }
    }

    NSArray *fenSelNames = @[@"getCurrentFen", @"getMainLineTcnString",
                              @"currentFen", @"fen", @"positionFen"];
    NSString *fen = nil;

    for (NSString *selName in fenSelNames) {
        SEL sel = NSSelectorFromString(selName);

        if ([gEngineCtrl respondsToSelector:sel]) {
            @try {
                typedef NSString *(*StrGetter)(id, SEL);
                NSString *result = ((StrGetter)objc_msgSend)(gEngineCtrl, sel);
                if ([result isKindOfClass:[NSString class]] && result.length > 10
                    && [result containsString:@"/"]) {
                    fen = result;
                    static NSString *sLoggedSel = nil;
                    if (![selName isEqualToString:sLoggedSel]) {
                        sLoggedSel = selName;
                        dbg([NSString stringWithFormat:@"ENGINE FEN via %@", selName]);
                    }
                    break;
                }
            } @catch (NSException *e) {}
        }
    }

    if (!fen) {
        @try {
            typedef NSString *(*StrGetter)(id, SEL);
            SEL fenSel = NSSelectorFromString(@"getCurrentFen");
            NSString *result = ((StrGetter)objc_msgSend)(gEngineCtrl, fenSel);
            if ([result isKindOfClass:[NSString class]] && result.length > 10
                && [result containsString:@"/"]) {
                fen = result;
                static BOOL sLoggedBrute = NO;
                if (!sLoggedBrute) { sLoggedBrute = YES; dbg(@"ENGINE FEN via brute getCurrentFen"); }
            }
        } @catch (NSException *e) {

            static BOOL sLoggedFail = NO;
            if (!sLoggedFail) {
                sLoggedFail = YES;
                dbg([NSString stringWithFormat:@"ENGINE no FEN method works: %@", e.reason]);
            }
            gEngineCtrl = nil;
            if (gDrawBoard || gBoardView) refreshBoardOverlays(gDrawBoard ?: gBoardView, gActiveFen);
            return;
        }
    }

    if (!fen) {
        if (gDrawBoard || gBoardView) refreshBoardOverlays(gDrawBoard ?: gBoardView, gActiveFen);
        return;
    }

    if (!gBoardView || ![(UIView *)gBoardView window]) {
        for (UIWindow *win in [UIApplication sharedApplication].windows) {
            if (win == gBtnWin || win == gMenuWin || win == gDrawToolbarWin) continue;
            UIView *board = findBoardArea(win, 0);
            if (board) { gBoardView = board; break; }
        }
    }
    gForcedFlip = -1;
    if (gBoardView) gDrawBoard = gBoardView;
    gActiveFen = [fen copy];
    refreshBoardOverlays(gDrawBoard ?: gBoardView, fen);

    if ([fen isEqualToString:gLastEngineFEN]) return;
    gLastEngineFEN = [fen copy];
    parseFEN(fen);

    if (!gEnabled) return;
    if (!shouldAssistSide(gSide)) { clearArrow(); return; }

    dbg([NSString stringWithFormat:@"ENGINE FEN: %@",
         [fen substringToIndex:MIN(fen.length, 55)]]);

    fetchMove(fen);
}

typedef void (*OrigLayout)(id, SEL);
static NSMutableDictionary *gOrigLayouts = nil;
static NSDate   *gLastLayoutCheck = nil;

static NSMutableSet *gClassPtrSet = nil;
static int gLastClassCount = 0;
static void buildClassPtrSet(void) {
    gClassPtrSet = [NSMutableSet set];
    unsigned int n = 0;
    Class *cl = objc_copyClassList(&n);
    for (unsigned int i = 0; i < n; i++)
        [gClassPtrSet addObject:[NSValue valueWithPointer:(__bridge const void *)cl[i]]];
    gLastClassCount = (int)n;
    if (cl) free(cl);
}
static NSString *safeClassName(const void *p) {
    if (!p) return nil;
    if (((uintptr_t)p & 0x7) != 0) return nil;
    if (malloc_size(p) == 0) return nil;
    Class c = object_getClass((__bridge id)p);
    if (!c) return nil;
    if (!gClassPtrSet) buildClassPtrSet();
    if (![gClassPtrSet containsObject:[NSValue valueWithPointer:(__bridge const void *)c]]) {
        int curCount = objc_getClassList(NULL, 0);
        if (curCount != gLastClassCount) buildClassPtrSet();
        if (![gClassPtrSet containsObject:[NSValue valueWithPointer:(__bridge const void *)c]])
            return nil;
    }
    return NSStringFromClass(c);
}

static NSString *buildBotFEN(UIView *board, int *outUserColor) {
    const void *boardPtr = (__bridge const void *)board;
    size_t boardAlloc = malloc_size(boardPtr);
    if (boardAlloc == 0) return nil;
    const uint8_t *base = (const uint8_t *)boardPtr;

    Ivar dragIv = class_getInstanceVariable([board class], "pieceDragView");
    if (dragIv) {
        ptrdiff_t dragOff = ivar_getOffset(dragIv);
        if (dragOff >= 0 && (size_t)(dragOff + sizeof(void *)) <= boardAlloc) {
            void *dp = *(void *const *)(base + dragOff);
            if (safeClassName(dp) && ((__bridge UIView *)dp).subviews.count > 0) return nil;
        }
    }

    Ivar povIv = class_getInstanceVariable([board class], "piecesOverlayView");
    ptrdiff_t povOff = povIv ? ivar_getOffset(povIv) : 408;
    if (povOff < 0 || (size_t)(povOff + sizeof(void *)) > boardAlloc) return nil;
    void *povPtr = *(void *const *)(base + povOff);
    if (!safeClassName(povPtr)) return nil;
    UIView *overlay = (__bridge UIView *)povPtr;

    CGFloat sq = board.bounds.size.width / 8.0;
    if (sq <= 0) return nil;

    const char *LETTERS = "PNBRQK";

    NSArray<UIView *> *snapshot = [overlay.subviews copy];

    uint8_t pcColor[64], pcType[64]; int pcCol[64], pcRow[64], pcN = 0;
    for (UIView *pv in snapshot) {
        if (![NSStringFromClass([pv class]) containsString:@"PieceView"]) continue;

        const void *pvp = (__bridge const void *)pv;
        size_t pvAlloc = malloc_size(pvp);
        if (pvAlloc == 0) continue;
        if (pv.layer.animationKeys.count > 0) return nil;
        if (pv.hidden || pv.alpha < 0.5) return nil;

        const uint8_t *pb = (const uint8_t *)pvp;
        Ivar pieceIv = class_getInstanceVariable([pv class], "piece");
        ptrdiff_t pieceOff = pieceIv ? ivar_getOffset(pieceIv) : 512;
        if (pieceOff < 0 || (size_t)(pieceOff + 17) > pvAlloc) continue;
        uint8_t color = *(pb + pieceOff + 0);
        uint8_t type  = *(pb + pieceOff + 16);
        if (color < 1 || color > 2 || type < 1 || type > 6) continue;

        Ivar ghostIv = class_getInstanceVariable([pv class], "isGhost");
        if (ghostIv) {
            ptrdiff_t ghostOff = ivar_getOffset(ghostIv);
            if (ghostOff >= 0 && (size_t)ghostOff < pvAlloc && *(pb + ghostOff)) return nil;
        }

        CGRect f = [pv convertRect:pv.bounds toView:board];
        CGFloat cx = CGRectGetMidX(f), cy = CGRectGetMidY(f);
        int scol = (int)(cx / sq);
        int srow = (int)(cy / sq);
        if (scol < 0 || scol > 7 || srow < 0 || srow > 7) continue;
        if (fabs(cx - (scol * sq + sq / 2)) > sq * 0.35 ||
            fabs(cy - (srow * sq + sq / 2)) > sq * 0.35) return nil;

        if (pcN < 64) {
            pcColor[pcN] = color; pcType[pcN] = type;
            pcCol[pcN] = scol;    pcRow[pcN] = srow;   pcN++;
        }
    }
    if (pcN < 2) return nil;

    double wSum = 0, bSum = 0; int wN = 0, bN = 0;
    for (int i = 0; i < pcN; i++) {
        if (pcColor[i] == 1) { wSum += pcRow[i]; wN++; }
        else                 { bSum += pcRow[i]; bN++; }
    }
    double wAvg = wN ? wSum / wN : 0.0;
    double bAvg = bN ? bSum / bN : 7.0;
    BOOL flipped = (wAvg < bAvg);
    int lblFlip = detectFlippedViaCoordinateLabels(board);
    if (lblFlip >= 0) flipped = lblFlip ? YES : NO;
    int objFlip = detectFlippedObjC(board);
    if (objFlip >= 0) flipped = objFlip ? YES : NO;
    Ivar flipIv = class_getInstanceVariable([board class], "isFlipped");
    if (flipIv) {
        const uint8_t *bb = (const uint8_t *)(__bridge const void *)board;
        flipped = (*(bb + ivar_getOffset(flipIv)) & 1) ? YES : NO;
    }

    char bd[8][8];
    memset(bd, 0, sizeof(bd));
    for (int i = 0; i < pcN; i++) {
        int rankIdx, file;
        if (!flipped) { rankIdx = 7 - pcRow[i]; file = pcCol[i]; }
        else          { rankIdx = pcRow[i];     file = 7 - pcCol[i]; }
        if (rankIdx < 0 || rankIdx > 7 || file < 0 || file > 7) continue;
        char ch = LETTERS[pcType[i] - 1];
        if (pcColor[i] == 2) ch = (char)(ch + 32);
        bd[rankIdx][file] = ch;
    }

    int wpN = 0, bpN = 0;
    double wpSum = 0, bpSum = 0;
    BOOL illegal = NO;
    for (int r = 0; r < 8; r++) {
        for (int f = 0; f < 8; f++) {
            char ch = bd[r][f];
            if (ch == 'P') { wpSum += r; wpN++; if (r == 0) illegal = YES; }
            else if (ch == 'p') { bpSum += r; bpN++; if (r == 7) illegal = YES; }
        }
    }
    BOOL statInverted = (wpN >= 4 && bpN >= 4 && (wpSum / wpN) - (bpSum / bpN) > 2.0);
    if (illegal || statInverted) {
        char rot[8][8];
        for (int r = 0; r < 8; r++)
            for (int f = 0; f < 8; f++) rot[r][f] = bd[7 - r][7 - f];
        memcpy(bd, rot, sizeof(bd));
        flipped = !flipped;
        static int sLastCorrected = -1;
        if (sLastCorrected != (flipped ? 1 : 0)) {
            sLastCorrected = flipped ? 1 : 0;
            dbg([NSString stringWithFormat:@"orientation corrected -> flipped=%d", flipped]);
        }
    }

    gForcedFlip = flipped ? 1 : 0;

    NSMutableString *pl = [NSMutableString string];
    for (int r = 7; r >= 0; r--) {
        int empty = 0;
        for (int file = 0; file < 8; file++) {
            char ch = bd[r][file];
            if (!ch) { empty++; }
            else {
                if (empty) { [pl appendFormat:@"%d", empty]; empty = 0; }
                [pl appendFormat:@"%c", ch];
            }
        }
        if (empty) [pl appendFormat:@"%d", empty];
        if (r > 0) [pl appendString:@"/"];
    }

    if (gPuzzleCtx) gBotSide = flipped ? 1 : 0;

    NSString *startpos = @"rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR";
    if (![pl isEqualToString:gLastBotPlacement]) {
        if (gPuzzleCtx) {
        } else if ([pl isEqualToString:startpos]) {
            gBotSide = 0;
            if (gAccCount > 0) resetAccuracy();
            [gUciSeq setString:@""];
        } else if (gHavePrevBoard) {

            int whiteMoved = 0, blackMoved = 0;
            for (int r = 0; r < 8; r++) {
                for (int f = 0; f < 8; f++) {
                    char now = bd[r][f];
                    if (now != 0 && now != gPrevBotBoard[r][f]) {
                        if (now >= 'A' && now <= 'Z') whiteMoved++;
                        else                          blackMoved++;
                    }
                }
            }

            if (whiteMoved == 0 && blackMoved == 0) return nil;

            if (whiteMoved > 0 && blackMoved == 0)      gBotSide = 1;
            else if (blackMoved > 0 && whiteMoved == 0) gBotSide = 0;

        } else {
            gBotSide = flipped ? 1 : 0;
        }
        memcpy(gPrevBotBoard, bd, sizeof(bd));
        gHavePrevBoard = YES;
        gLastBotPlacement = [pl copy];
    }

    NSMutableString *cas = [NSMutableString string];
    if (bd[0][4] == 'K' && bd[0][7] == 'R') [cas appendString:@"K"];
    if (bd[0][4] == 'K' && bd[0][0] == 'R') [cas appendString:@"Q"];
    if (bd[7][4] == 'k' && bd[7][7] == 'r') [cas appendString:@"k"];
    if (bd[7][4] == 'k' && bd[7][0] == 'r') [cas appendString:@"q"];
    if (cas.length == 0) [cas setString:@"-"];

    if (outUserColor) *outUserColor = flipped ? 1 : 0;

    return [NSString stringWithFormat:@"%@ %@ %@ - 0 1",
            pl, gBotSide ? @"b" : @"w", cas];
}

static BOOL processBotBoard(UIView *board) {
    if (!board || !board.window) return NO;

    if (![NSStringFromClass([board class]) isEqualToString:@"SwiftChessBoard.ChessBoard"])
        return NO;
    if (!isBoardOnScreen(board)) return NO;
    gBotBoard = board;
    dumpMoveSelectors(board, @"board");

    BOOL inBotGame = NO;
    gPuzzleCtx = NO;
    UIResponder *pr = board;
    for (int pd = 0; pd < 14 && pr; pd++) {
        NSString *cn = NSStringFromClass([pr class]);
        if ([cn containsString:@"Puzzle"] || [cn containsString:@"Tactics"]) {
            inBotGame = YES; gPuzzleCtx = YES; break;
        }
        if ([cn containsString:@"PlayBot"] || [cn containsString:@"Coach"] ||
            [cn containsString:@"Lesson"]) { inBotGame = YES; break; }
        pr = [pr nextResponder];
    }
    if (!inBotGame) return NO;

    gOnlineGame = nil;
    gBoardView = board;
    gDrawBoard = board;
    int userColor = 0;
    NSString *fen = buildBotFEN(board, &userColor);
    if (!fen) {
        if (gActiveFen.length) refreshBoardOverlays(board, gActiveFen);
        return YES;
    }

    setMyColor(userColor, @"processBotBoard");
    gActiveFen = [fen copy];
    static NSString *sLastBotFen = nil;
    if (![fen isEqualToString:sLastBotFen]) {
        sLastBotFen = [fen copy];
        dbg([NSString stringWithFormat:@"BOT FEN: %@", fen]);
    }
    refreshBoardOverlays(board, fen);
    if (gEnabled) {
        if (shouldAssistSide(gBotSide)) {
            fetchMove(fen);
        } else {
            clearArrow();
            if (gBotSide != userColor) analyzeUserMove(fen);
        }
    }
    return YES;
}

static UIView *resolveDrawBoard(UIView *v) {
    UIView *cur = v;
    for (int i = 0; cur && i < 12; i++) {
        if ([NSStringFromClass([cur class]) isEqualToString:@"SwiftChessBoard.ChessBoard"])
            return cur;
        cur = cur.superview;
    }
    return v;
}

static NSString *buildPuzzleFENFromLabels(UIView *board) {
    if (!board || !board.window) return nil;
    CGRect boardRect = [board convertRect:board.bounds toView:nil];
    if (boardRect.size.width < 40) return nil;

    int flipped = -1;
    @try {
        SEL fs = NSSelectorFromString(@"isFlipped");
        if ([board respondsToSelector:fs]) flipped = ((BOOL (*)(id, SEL))objc_msgSend)(board, fs) ? 1 : 0;
    } @catch (NSException *e) {}

    char bd[8][8];
    memset(bd, 0, sizeof(bd));
    int count = 0;
    double wY = 0, bY = 0;
    int wN = 0, bN = 0;

    NSMutableArray<UIView *> *stack = [NSMutableArray arrayWithObject:board.window];
    int visited = 0;
    while (stack.count && visited < 5000) {
        UIView *vw = [stack lastObject];
        [stack removeLastObject];
        visited++;
        for (UIView *sub in vw.subviews) [stack addObject:sub];

        NSString *al = nil;
        @try { al = vw.accessibilityLabel; } @catch (NSException *e) {}
        if (al.length < 7) continue;
        BOOL white;
        if ([al hasPrefix:@"White "]) white = YES;
        else if ([al hasPrefix:@"Black "]) white = NO;
        else continue;

        NSString *rest = [al substringFromIndex:6];
        if (rest.length < 3) continue;
        NSString *sq = [rest substringFromIndex:rest.length - 2];
        NSString *pieceName = [[rest substringToIndex:rest.length - 2]
            stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        if ([pieceName hasSuffix:@" on"]) {
            pieceName = [[pieceName substringToIndex:pieceName.length - 3]
                stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        }
        unichar ff = [sq characterAtIndex:0], rr = [sq characterAtIndex:1];
        if (ff < 'a' || ff > 'h' || rr < '1' || rr > '8') continue;

        CGRect wf = [vw convertRect:vw.bounds toView:nil];
        if (!CGRectContainsPoint(boardRect, CGPointMake(CGRectGetMidX(wf), CGRectGetMidY(wf)))) continue;

        char pc = 0;
        if ([pieceName isEqualToString:@"Pawn"])   pc = 'P';
        else if ([pieceName isEqualToString:@"Knight"]) pc = 'N';
        else if ([pieceName isEqualToString:@"Bishop"]) pc = 'B';
        else if ([pieceName isEqualToString:@"Rook"])   pc = 'R';
        else if ([pieceName isEqualToString:@"Queen"])  pc = 'Q';
        else if ([pieceName isEqualToString:@"King"])   pc = 'K';
        else continue;
        if (!white) pc = (char)tolower(pc);

        int file = ff - 'a', rank = rr - '1';
        bd[rank][file] = pc;
        count++;
        if (white) { wY += CGRectGetMidY(wf); wN++; }
        else       { bY += CGRectGetMidY(wf); bN++; }
    }
    if (count < 2 || count > 32) return nil;

    int wk = 0, bk = 0;
    for (int r = 0; r < 8; r++)
        for (int f = 0; f < 8; f++) {
            if (bd[r][f] == 'K') wk++;
            else if (bd[r][f] == 'k') bk++;
        }
    if (wk != 1 || bk != 1) return nil;

    NSMutableString *pl = [NSMutableString string];
    for (int r = 7; r >= 0; r--) {
        int e = 0;
        for (int f = 0; f < 8; f++) {
            char c = bd[r][f];
            if (!c) { e++; }
            else { if (e) { [pl appendFormat:@"%d", e]; e = 0; } [pl appendFormat:@"%c", c]; }
        }
        if (e) [pl appendFormat:@"%d", e];
        if (r > 0) [pl appendString:@"/"];
    }

    NSMutableString *cas = [NSMutableString string];
    if (bd[0][4] == 'K' && bd[0][7] == 'R') [cas appendString:@"K"];
    if (bd[0][4] == 'K' && bd[0][0] == 'R') [cas appendString:@"Q"];
    if (bd[7][4] == 'k' && bd[7][7] == 'r') [cas appendString:@"k"];
    if (bd[7][4] == 'k' && bd[7][0] == 'r') [cas appendString:@"q"];
    if (!cas.length) [cas setString:@"-"];

    NSString *fenW = [NSString stringWithFormat:@"%@ w %@ - 0 1", pl, cas];
    NSString *fenB = [NSString stringWithFormat:@"%@ b %@ - 0 1", pl, cas];

    if (flipped == 1) return StockfishFenLegal([fenB UTF8String]) ? fenB : nil;
    if (flipped == 0) return StockfishFenLegal([fenW UTF8String]) ? fenW : nil;

    BOOL okW = StockfishFenLegal([fenW UTF8String]);
    BOOL okB = StockfishFenLegal([fenB UTF8String]);
    if (okW && !okB) return fenW;
    if (okB && !okW) return fenB;
    if (!okW && !okB) return nil;
    double wAvg = wN ? wY / wN : 0, bAvg = bN ? bY / bN : 0;
    return (bN && wN && bAvg > wAvg) ? fenB : fenW;
}

static BOOL drivePuzzle(UIView *board) {
    NSString *pf = buildPuzzleFENFromLabels(board);
    if (!pf.length) return NO;
    parseFEN(pf);
    setMyColor(gSide, @"drivePuzzle");
    gActiveFen = [pf copy];
    static NSString *sLastPuzzleFen = nil;
    if (![pf isEqualToString:sLastPuzzleFen]) {
        sLastPuzzleFen = [pf copy];
        dbg([NSString stringWithFormat:@"PUZZLE FEN: %@", pf]);
    }
    gForcedFlip = -1;
    gDrawBoard = board;
    refreshBoardOverlays(board, pf);
    if (gEnabled) {
        if (shouldAssistSide(gSide)) fetchMove(pf);
        else clearArrow();
    }
    return YES;
}

static void hook_layoutSubviews(id self, SEL _cmd) {

    Class c = [self class];
    while (c) {
        NSValue *origVal = gOrigLayouts[NSStringFromClass(c)];
        if (origVal) {
            OrigLayout orig = NULL;
            [origVal getValue:&orig];
            if (orig && orig != hook_layoutSubviews) orig(self, _cmd);
            break;
        }
        c = class_getSuperclass(c);
    }
    if (!gEnabled && !gStalemateGuard && !gDrawMode && gUserArrows.count == 0 && gUserHighlights.count == 0) return;

    UIView *boardSelf = (UIView *)self;
    if (!boardSelf.window) return;
    if (CGRectIsEmpty(boardSelf.bounds)) return;

    if (!isBoardOnScreen(boardSelf)) return;

    gBoardView = boardSelf;
    if (boardSelf != gBotBoard && !(gBotBoard && isBoardOnScreen(gBotBoard))) {
        gForcedFlip = -1;
    }

    refreshBoardOverlays(gDrawBoard ?: boardSelf, gActiveFen);

    NSDate *now = [NSDate date];
    if (gLastLayoutCheck && [now timeIntervalSinceDate:gLastLayoutCheck] < 0.5) return;
    gLastLayoutCheck = now;

    if (processBotBoard(boardSelf)) gBotSeen = [NSDate date];

    @try {
        typedef id (*IdGetter)(id, SEL);
        IdGetter getObj = (IdGetter)objc_msgSend;
        typedef NSString *(*StrGetter)(id, SEL);
        StrGetter strGet = (StrGetter)objc_msgSend;
        typedef NSInteger (*IntGetter)(id, SEL);
        IntGetter getInt = (IntGetter)objc_msgSend;

        static NSInteger gLastRawColor = -99;
        SEL colorSel = NSSelectorFromString(@"myPieceColor");
        if ([self respondsToSelector:colorSel]) {

            gOnlineDrawBoard = boardSelf;
            NSInteger raw = getInt(self, colorSel);
            if (raw != gLastRawColor) {
                gLastRawColor = raw;
                dbg([NSString stringWithFormat:@"myPieceColor raw=%ld", (long)raw]);
            }

            if (raw == 1) setMyColor(0, [NSString stringWithFormat:@"myPieceColor raw=1 %@", NSStringFromClass([self class])]);
            else if (raw == 2) setMyColor(1, [NSString stringWithFormat:@"myPieceColor raw=2 %@", NSStringFromClass([self class])]);
            else if (raw == 0) {

                SEL flipSel = NSSelectorFromString(@"isFlipped");
                if ([self respondsToSelector:flipSel]) {
                    typedef BOOL (*BoolGetter)(id, SEL);
                    BOOL flipped = ((BoolGetter)objc_msgSend)(self, flipSel);
                    setMyColor(flipped ? 1 : 0, [NSString stringWithFormat:@"raw=0 isFlipped=%d %@", flipped, NSStringFromClass([self class])]);
                }
            }
        } else {

            SEL flipSel2 = NSSelectorFromString(@"isFlipped");
            if ([self respondsToSelector:flipSel2]) {
                typedef BOOL (*BoolGetter)(id, SEL);
                BOOL flipped = ((BoolGetter)objc_msgSend)(self, flipSel2);
                NSInteger newColor = flipped ? 1 : 0;
                if (newColor != gMyColor) {
                    setMyColor(newColor, [NSString stringWithFormat:@"isFlipped-only %@", NSStringFromClass([self class])]);
                    dbg([NSString stringWithFormat:@"color via isFlipped: %@",
                         flipped ? @"black" : @"white"]);
                }
            } else {
                static BOOL gLoggedNoColor = NO;
                if (!gLoggedNoColor) {
                    gLoggedNoColor = YES;
                    dbg(@"WARN: board has no myPieceColor or isFlipped");
                }
            }
        }

        NSArray *gameSelNames = @[@"game", @"chessGame", @"puzzle", @"currentGame",
                                  @"gameModel", @"chessBoardModel", @"boardModel",
                                  @"viewModel", @"botGame", @"playGame", @"activeGame",
                                  @"coachGame", @"lessonGame", @"practiceGame"];
        UIResponder *resp = [(UIView *)self nextResponder];
        id game = nil;
        int chainDepth = 0;
        static NSString *gLoggedChainVC = nil;
        NSMutableString *chainLog = [NSMutableString string];

        while (resp && chainDepth < 20) {
            [chainLog appendFormat:@"%@→", NSStringFromClass([resp class])];
            for (NSString *selName in gameSelNames) {
                SEL sel = NSSelectorFromString(selName);
                if ([resp respondsToSelector:sel]) {
                    @try {
                        id obj = getObj(resp, sel);
                        if (obj) {
                            game = obj;
                            NSString *vcName = NSStringFromClass([resp class]);
                            if (![vcName isEqualToString:gLoggedChainVC]) {
                                gLoggedChainVC = vcName;
                                dbg([NSString stringWithFormat:@"game via .%@ on %@ (class: %@)",
                                     selName, vcName, NSStringFromClass([obj class])]);
                            }
                            break;
                        }
                    } @catch (NSException *e) {}
                }
            }
            if (game) break;
            resp = [resp nextResponder];
            chainDepth++;
        }

        NSString *currentFEN = nil;

        if (game) {
            SEL encSel = NSSelectorFromString(@"encodedMoves");
            if ([game respondsToSelector:encSel]) {
                gOnlineGame = game;
                dumpMoveSelectors(game, @"game");
                gOnlineSeen = [NSDate date];
                gBotBoard = nil;
                NSString *encoded = strGet(game, encSel);
                NSString *encKey = encoded.length ? encoded : @"__EMPTY__";
                if ([encKey isEqualToString:gLastEncoded]) return;
                gLastEncoded = [encKey copy];

                SEL iFenSel = NSSelectorFromString(@"initialFEN");
                NSString *initialFEN = nil;
                if ([game respondsToSelector:iFenSel]) initialFEN = strGet(game, iFenSel);
                if (!initialFEN.length) initialFEN = @"rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1";
                currentFEN = decodeTCNToFEN(initialFEN, encoded);
            }
        }

        if (!currentFEN && gHookedEngine) {
            SEL hFenSel = NSSelectorFromString(@"getCurrentFen");
            if ([gHookedEngine respondsToSelector:hFenSel]) {
                @try {
                    typedef NSString *(*StrGetter2)(id, SEL);
                    NSString *hfen = ((StrGetter2)objc_msgSend)(gHookedEngine, hFenSel);
                    if (hfen.length > 10 && [hfen containsString:@"/"]) {
                        if ([hfen isEqualToString:gLastEncoded]) return;
                        gLastEncoded = [hfen copy];
                        parseFEN(hfen);
                        currentFEN = hfen;
                        static BOOL gLoggedHk = NO;
                        if (!gLoggedHk) {
                            gLoggedHk = YES;
                            dbg([NSString stringWithFormat:@"FEN via hooked %@",
                                 NSStringFromClass([gHookedEngine class])]);
                        }
                    }
                } @catch (NSException *e) {}
            }
        }

        if (!currentFEN) {

            NSMutableArray *probeTargets = [NSMutableArray array];

            NSArray *linkProps = @[@"delegate", @"dataSource", @"boardOwner", @"owner",
                                    @"coordinator", @"interactor", @"presenter"];
            for (NSString *lp in linkProps) {
                SEL lpSel = NSSelectorFromString(lp);
                if ([self respondsToSelector:lpSel]) {
                    @try {
                        id linked = getObj(self, lpSel);
                        if (linked) [probeTargets addObject:linked];
                    } @catch (NSException *e) {}
                }
            }

            UIResponder *r2 = [(UIView *)self nextResponder];
            int d2 = 0;
            while (r2 && d2 < 15) {
                [probeTargets addObject:r2];
                r2 = [r2 nextResponder];
                d2++;
            }

            SEL fenSel = NSSelectorFromString(@"getCurrentFen");
            NSArray *controllerProps = @[@"gameController", @"chessGameController",
                                         @"engineController", @"interactor", @"boardOwner"];

            for (id target in probeTargets) {

                if ([target respondsToSelector:fenSel]) {
                    @try {
                        NSString *fen = strGet(target, fenSel);
                        if (fen.length > 10 && [fen containsString:@"/"]) {
                            if ([fen isEqualToString:gLastEncoded]) return;
                            gLastEncoded = [fen copy];
                            parseFEN(fen);
                            currentFEN = fen;
                            static BOOL gLoggedEngine = NO;
                            if (!gLoggedEngine) {
                                gLoggedEngine = YES;
                                dbg([NSString stringWithFormat:@"FEN via getCurrentFen on %@",
                                     NSStringFromClass([target class])]);
                            }
                            break;
                        }
                    } @catch (NSException *e) {}
                }

                for (NSString *cp in controllerProps) {
                    SEL cpSel = NSSelectorFromString(cp);
                    if (![target respondsToSelector:cpSel]) continue;
                    @try {
                        id controller = getObj(target, cpSel);
                        if (!controller) continue;

                        if ([controller respondsToSelector:fenSel]) {
                            NSString *fen = strGet(controller, fenSel);
                            if (fen.length > 10 && [fen containsString:@"/"]) {
                                if ([fen isEqualToString:gLastEncoded]) return;
                                gLastEncoded = [fen copy];
                                parseFEN(fen);
                                currentFEN = fen;
                                static BOOL gLoggedCtrl = NO;
                                if (!gLoggedCtrl) {
                                    gLoggedCtrl = YES;
                                    dbg([NSString stringWithFormat:@"FEN via .%@.getCurrentFen on %@",
                                         cp, NSStringFromClass([target class])]);
                                }
                            }
                        }

                        if (!currentFEN) {
                            SEL encSel2 = NSSelectorFromString(@"encodedMoves");
                            if ([controller respondsToSelector:encSel2]) {
                                if (!game) game = controller;
                            }
                        }
                    } @catch (NSException *e) {}
                    if (currentFEN) break;
                }
                if (currentFEN) break;
            }
        }

        if (!currentFEN) {
            NSArray *fenSelNames = @[@"fen", @"currentFEN", @"fenString", @"position",
                                     @"boardFEN", @"fenAfterMove", @"currentPosition",
                                     @"positionFEN", @"boardPosition", @"gameFEN",
                                     @"getCurrentFen"];

            NSMutableArray *targets = [NSMutableArray arrayWithObject:self];
            UIResponder *r3 = [(UIView *)self nextResponder];
            int d3 = 0;
            while (r3 && d3 < 15) {
                [targets addObject:r3];
                r3 = [r3 nextResponder];
                d3++;
            }

            for (id target in targets) {
                for (NSString *selName in fenSelNames) {
                    SEL sel = NSSelectorFromString(selName);
                    if ([target respondsToSelector:sel]) {
                        @try {
                            id result = getObj(target, sel);
                            if ([result isKindOfClass:[NSString class]] && [result length] > 10
                                && [result containsString:@"/"]) {
                                NSString *fen = (NSString *)result;
                                if ([fen isEqualToString:gLastEncoded]) return;
                                gLastEncoded = [fen copy];
                                parseFEN(fen);
                                currentFEN = fen;
                                static NSString *gLoggedFenSrc = nil;
                                NSString *src = [NSString stringWithFormat:@".%@ on %@", selName, NSStringFromClass([target class])];
                                if (![src isEqualToString:gLoggedFenSrc]) {
                                    gLoggedFenSrc = src;
                                    dbg([NSString stringWithFormat:@"FEN via %@", src]);
                                }
                                break;
                            }
                        } @catch (NSException *e) {}
                    }
                }
                if (currentFEN) break;
            }
        }

        if (!game && !currentFEN) {
            static NSString *gLastFailChain = nil;
            static NSDate *gLastFailLog = nil;
            BOOL shouldLog = NO;
            if (![chainLog isEqualToString:gLastFailChain]) shouldLog = YES;
            if (gLastFailLog && [[NSDate date] timeIntervalSinceDate:gLastFailLog] > 10.0) shouldLog = YES;
            if (!gLastFailLog) shouldLog = YES;
            if ([chainLog containsString:@"Puzzle"] && [NSStringFromClass([self class]) hasPrefix:@"CH"]) {
                gPuzzleBoard = (UIView *)self;
                if (drivePuzzle((UIView *)self)) return;
            }
            if (shouldLog && chainLog.length) {
                gLastFailChain = [chainLog copy];
                gLastFailLog = [NSDate date];
                dbg([NSString stringWithFormat:@"no game/FEN in chain: %@", chainLog]);
            }
            return;
        }

        if (!currentFEN) return;

        if (currentFEN.length) {
            gActiveFen = [currentFEN copy];
            gForcedFlip = -1;
            gDrawBoard = gOnlineDrawBoard ?: resolveDrawBoard(boardSelf);
            refreshBoardOverlays(gDrawBoard, currentFEN);
            if (!gEnabled) return;
            if (!shouldAssistSide(gSide)) {
                dispatch_async(dispatch_get_main_queue(), ^{ clearArrow(); });
                return;
            }
            dbg([NSString stringWithFormat:@"FEN: %@", [currentFEN substringToIndex:MIN(currentFEN.length, 55)]]);
            fetchMove(currentFEN);
        }
    } @catch (NSException *ex) {
        dbg([NSString stringWithFormat:@"layout err: %@", ex.reason]);
    }
}

typedef void (*OrigSetEncoded)(id, SEL, NSString *);
static OrigSetEncoded gOrigSetEncoded = NULL;

static void hook_setEncodedMoves(id self, SEL _cmd, NSString *encoded) {
    if (gOrigSetEncoded) gOrigSetEncoded(self, _cmd, encoded);
    if (!gEnabled && !gStalemateGuard && !gDrawMode) return;
    NSString *encCopy = encoded ? [encoded copy] : @"";
    @try {
        typedef NSString *(*StrGetter)(id, SEL);
        SEL iFenSel = NSSelectorFromString(@"initialFEN");
        NSString *initialFEN = nil;
        if ([self respondsToSelector:iFenSel]) initialFEN = [((StrGetter)objc_msgSend)(self, iFenSel) copy];
        if (!initialFEN.length) initialFEN = @"rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1";
        __weak id weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!gEnabled && !gStalemateGuard && !gDrawMode) return;
            id strongSelf = weakSelf;
            if (strongSelf) {
                gOnlineGame = strongSelf;
                gOnlineSeen = [NSDate date];
                dumpMoveSelectors(strongSelf, @"game");
            }
            if (encCopy.length == 0 && gAccCount > 0) resetAccuracy();
            NSString *currentFEN = decodeTCNToFEN(initialFEN, encCopy);
            if (currentFEN.length) {
                parseFEN(currentFEN);
                gActiveFen = [currentFEN copy];
                gForcedFlip = -1;
                refreshBoardOverlays(gDrawBoard ?: gBoardView, currentFEN);
                if (!gEnabled || !shouldAssistSide(gSide)) return;
                dbg([NSString stringWithFormat:@"FEN(setter): %@", [currentFEN substringToIndex:MIN(currentFEN.length, 55)]]);
                fetchMove(currentFEN);
            }
        });
    } @catch (NSException *ex) {
        dbg([NSString stringWithFormat:@"setter err: %@", ex.reason]);
    }
}

@interface CHAppDelegate : NSObject
- (void)applicationDidBecomeActive:(id)app;
@end

%hook CHAppDelegate
- (void)applicationDidBecomeActive:(id)app {
    %orig;
    loadPrefs();
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        setupFloatingButton();
    });
}
%end

static void installBoardHooks(void) {
    NSArray *boardClassNames = @[
        @"CHBoardView",
        @"CHSoloBoardView",
        @"CHSimpleBoardView",
        @"CHDiagramBoardView",
        @"CHAnalysisBoardView"
    ];
    SEL layoutSel = @selector(layoutSubviews);
    for (NSString *name in boardClassNames) {
        if (gOrigLayouts[name]) continue;
        Class cls = objc_getClass(name.UTF8String);
        if (!cls) continue;
        Method m = class_getInstanceMethod(cls, layoutSel);
        if (!m || method_getImplementation(m) == (IMP)hook_layoutSubviews) continue;

        OrigLayout orig = NULL;
        MSHookMessageEx(cls, layoutSel, (IMP)hook_layoutSubviews, (IMP *)&orig);
        if (orig && orig != hook_layoutSubviews) {
            gOrigLayouts[name] = [NSValue valueWithBytes:&orig objCType:@encode(OrigLayout)];
        }
        dbg([NSString stringWithFormat:@"HOOKED layoutSubviews on %@", name]);
    }

    unsigned int scCount = 0;
    Class *scClasses = objc_copyClassList(&scCount);
    for (unsigned int i = 0; i < scCount; i++) {
        NSString *scName = NSStringFromClass(scClasses[i]);
        if ([scName containsString:@"SwiftChessBoard"] &&
            ([scName containsString:@"BoardView"] || [scName hasSuffix:@"ChessBoard"])) {
            if (gOrigLayouts[scName]) continue;
            Method m = class_getInstanceMethod(scClasses[i], layoutSel);
            if (!m || method_getImplementation(m) == (IMP)hook_layoutSubviews) continue;
            OrigLayout orig = NULL;
            MSHookMessageEx(scClasses[i], layoutSel, (IMP)hook_layoutSubviews, (IMP *)&orig);
            if (orig && orig != hook_layoutSubviews) {
                gOrigLayouts[scName] = [NSValue valueWithBytes:&orig objCType:@encode(OrigLayout)];
            }
            dbg([NSString stringWithFormat:@"HOOKED layoutSubviews on %@ (SwiftBoard)", scName]);
        }
    }
    free(scClasses);

    static BOOL sSwiftFenHooked = NO;
    if (!sSwiftFenHooked) {

        if (!gSwiftStringBridge) {
            gSwiftStringBridge = (SwiftStringBridgeFunc)dlsym(RTLD_DEFAULT,
                "$sSS10FoundationE19_bridgeToObjectiveCSo8NSStringCyF");
            if (gSwiftStringBridge) {
                dbg(@"Found Swift String bridge");
            } else {
                dbg(@"WARN: Swift String bridge NOT found");
            }
        }

        if (gSwiftStringBridge) {
            NSArray *fenSymbols = @[
                @"$s16EngineController19ChessGameControllerC13getCurrentFenSSyF",
                @"$s16EngineController04ChessB0C13getCurrentFenSSyF",
                @"$s16EngineController04ChessbC0C13getCurrentFenSSyF",
            ];
            for (NSString *sym in fenSymbols) {
                void *ptr = dlsym(RTLD_DEFAULT, sym.UTF8String);
                if (ptr) {
                    MSHookFunction(ptr, (void *)hook_swiftGetFen, (void **)&gOrigSwiftGetFen);
                    gSwiftHookActive = YES;
                    sSwiftFenHooked = YES;
                    dbg([NSString stringWithFormat:@"HOOKED Swift getCurrentFen: %@", sym]);
                    break;
                }
            }

            if (!sSwiftFenHooked) {
                NSArray *tcnSymbols = @[
                    @"$s16EngineController19ChessGameControllerC20getMainLineTcnStringSSyF",
                    @"$s16EngineController04ChessB0C20getMainLineTcnStringSSyF",
                ];
                for (NSString *sym in tcnSymbols) {
                    void *ptr = dlsym(RTLD_DEFAULT, sym.UTF8String);
                    if (ptr) {
                        MSHookFunction(ptr, (void *)hook_swiftGetTcn, (void **)&gOrigSwiftGetTcn);
                        gSwiftHookActive = YES;
                        sSwiftFenHooked = YES;
                        dbg([NSString stringWithFormat:@"HOOKED Swift getMainLineTcnString: %@", sym]);
                        break;
                    }
                }
            }

            if (!sSwiftFenHooked) {

                NSArray *broadSymbols = @[

                    @"$s15ChessPlayBot19ChessGameControllerC13getCurrentFenSSyF",
                    @"$s5Chess19ChessGameControllerC13getCurrentFenSSyF",
                    @"$s9ChessGame19ChessGameControllerC13getCurrentFenSSyF",

                    @"$s16EngineController14GameControllerC13getCurrentFenSSyF",
                    @"$s16EngineController0B0C13getCurrentFenSSyF",

                    @"$s16EngineController19ChessGameControllerC13getCurrentFenSSyFTj",
                    @"$s16EngineController19ChessGameControllerC13getCurrentFenSSyFTq",
                ];
                for (NSString *sym in broadSymbols) {
                    void *ptr = dlsym(RTLD_DEFAULT, sym.UTF8String);
                    if (ptr) {
                        MSHookFunction(ptr, (void *)hook_swiftGetFen, (void **)&gOrigSwiftGetFen);
                        gSwiftHookActive = YES;
                        sSwiftFenHooked = YES;
                        dbg([NSString stringWithFormat:@"HOOKED Swift FEN (broad): %@", sym]);
                        break;
                    }
                }
            }
        }
    }

    static BOOL sEncodedHooked = NO;
    if (!sEncodedHooked) {
        unsigned int count = 0;
        Class *classes = objc_copyClassList(&count);
        SEL target = NSSelectorFromString(@"setEncodedMoves:");
        for (unsigned int i = 0; i < count; i++) {
            Method m = class_getInstanceMethod(classes[i], target);
            if (m && method_getImplementation(m) != (IMP)hook_setEncodedMoves) {
                NSString *name = NSStringFromClass(classes[i]);
                if ([name hasPrefix:@"UI"] || [name hasPrefix:@"NS"] || [name hasPrefix:@"_"]) continue;
                OrigSetEncoded orig = NULL;
                MSHookMessageEx(classes[i], target, (IMP)hook_setEncodedMoves, (IMP *)&orig);
                if (orig && orig != hook_setEncodedMoves) gOrigSetEncoded = orig;
                dbg([NSString stringWithFormat:@"HOOKED setEncodedMoves: on %@", name]);
                sEncodedHooked = YES;
                break;
            }
        }
        free(classes);
    }
}

%ctor {
    gLoadTime = [NSDate date];
    gOrigLayouts = [NSMutableDictionary dictionary];
    loadPrefs();
    dbg(@"loaded v2.5.2 (SF18 + Maia3)");
    EngineStart();

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSArray *candidates = maiaCandidatePaths();
        __block BOOL found = NO;
        for (NSString *c in candidates) {
            if ([[NSFileManager defaultManager] fileExistsAtPath:c]) {
                found = YES;
                BOOL ok = MaiaLoad([c UTF8String]);
                dbg([NSString stringWithFormat:@"maia load %@: %@", ok ? @"OK" : @"FAIL", c]);
                break;
            }
        }
        if (!found) {
            dbg(@"maia: model not on disk — using embedded copy");
            BOOL ok = MaiaLoadEmbedded();
            dbg([NSString stringWithFormat:@"maia embedded load: %@", ok ? @"OK" : @"FAIL"]);
        }
    });

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        installBoardHooks();
    });

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.0 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        installBoardHooks();
    });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(8.0 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        installBoardHooks();
    });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(15.0 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        installBoardHooks();
    });

    [[NSNotificationCenter defaultCenter] addObserverForName:UIDeviceOrientationDidChangeNotification
                                                      object:nil
                                                       queue:[NSOperationQueue mainQueue]
                                                  usingBlock:^(NSNotification *note) {
        clampFloatingControlsToScreen();
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.15 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            clampFloatingControlsToScreen();
            UIView *b = gDrawBoard ?: gBoardView ?: gBotBoard;
            if (b) refreshBoardOverlays(b, gActiveFen);
        });
    }];

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        [NSTimer scheduledTimerWithTimeInterval:0.5 repeats:YES block:^(NSTimer *t) {
            enginePollTick();
        }];
        dbg(@"engine poller started");

    });
}
