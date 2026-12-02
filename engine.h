#import <Foundation/Foundation.h>

typedef struct EngineLine {
    char move[8];
    bool hasScore;
    bool isMate;
    int  score;
    bool isEngineBest;
} EngineLine;

typedef void (^EngineResultBlock)(const EngineLine *lines, int count);

#ifdef __cplusplus
extern "C" {
#endif

void EngineStart(void);

void EngineGo(const char *fen, int depth, int elo, int multipv, EngineResultBlock done);

void EngineGoSearchMoves(const char *fen, int depth, int elo, int multipv, const char *searchMoves, EngineResultBlock done);

int StockfishLegalMoves(const char *fen, char *out, int maxMoves);

bool StockfishFenLegal(const char *fen);

bool StockfishSeenSquares(const char *fen, int attackerColor, uint8_t out64[64]);

#ifdef __cplusplus
}
#endif
