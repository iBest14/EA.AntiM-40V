//+------------------------------------------------------------------+
//|                                      EA_Acorralamiento_AntiM.mq5 |
//|                                           Copyright 2025, DevTeam |
//|                                             https://www.mql5.com |
//+------------------------------------------------------------------+
#property copyright "Copyright 2025, DevTeam"
#property link      "https://www.mql5.com"
#property version   "40.00"
#property strict

#include <Trade\Trade.mqh>
#include <Trade\SymbolInfo.mqh>
#include <Trade\PositionInfo.mqh>
#include <Trade\OrderInfo.mqh>

// Instancias globales
CTrade trade;
CSymbolInfo m_symbol;
CPositionInfo m_position;
COrderInfo m_order;

// Parámetros de entrada
input double   start_lot = 0.1;                    // Lote inicial
input double   lot_multiplier = 1.5;                // Multiplicador para anti-martingala
input int      pending_orders_per_side = 1;         // Órdenes pendientes por lado
input int      distance_between_orders = 150;       // Distancia entre órdenes (puntos)
input double   max_lot = 5.0;                       // Lote máximo permitido
input int      max_orders_per_side = 10;            // Máximo de órdenes activas por lado
input bool     use_break_even = true;               // Activar Break Even dinámico
input int      spread_buffer_for_BE = 10;           // Puntos adicionales para BE
input double   target_profit_usd = 7.0;           // Ganancia objetivo en USD
input bool     use_auto_adjust_distance = false;    // Activar autoajuste de distancia
input string   auto_adjust_mode = "orders";         // Modo: speed/float/orders/manual
input int      magic_number = 12345;                // Magic Number
input int      slippage = 10;                       // Slippage permitido
input string   comment_order = "EA_Acorralamiento"; // Comentario de operaciones
input string   trade_direction = "both";            // Dirección: both/buy_only/sell_only

// Variables globales
datetime lastActionTime = 0;
double currentDistanceBuy = 0;
double currentDistanceSell = 0;
int buyOrdersCount = 0;
int sellOrdersCount = 0;
double totalFloatingPL = 0;
bool isInitialized = false;
double lastBuyPrice = 0;
double lastSellPrice = 0;
int buyLevelCounter = 0;
int sellLevelCounter = 0;

// Arrays para rastrear niveles ocupados
bool buyLevelsOccupied[];
bool sellLevelsOccupied[];

// Estructura para rastrear órdenes cerradas en BE
struct ClosedOrderInfo {
    double price;
    double lot;
    ENUM_ORDER_TYPE originalType;
    datetime closeTime;
};

ClosedOrderInfo closedOrders[];
int closedOrdersCount = 0;

// Estructura para gestión de niveles
struct LevelInfo {
    double price;
    double lot;
    int level;
    ulong ticket;
};

LevelInfo buyLevels[];
LevelInfo sellLevels[];

// Tickets de las órdenes iniciales (que nunca tendrán BE)
ulong initialBuyTicket = 0;
ulong initialSellTicket = 0;

//+------------------------------------------------------------------+
//| Expert initialization function                                    |
//+------------------------------------------------------------------+
int OnInit()
{
    // Inicializar símbolo
    if(!m_symbol.Name(_Symbol))
    {
        Print("Error al inicializar símbolo");
        return(INIT_FAILED);
    }
    
    // Configurar trade
    trade.SetExpertMagicNumber(magic_number);
    trade.SetDeviationInPoints(slippage);
    trade.SetTypeFilling(ORDER_FILLING_IOC);
    
    // Inicializar arrays
    ArrayResize(buyLevels, pending_orders_per_side + 1);
    ArrayResize(sellLevels, pending_orders_per_side + 1);
    ArrayResize(buyLevelsOccupied, pending_orders_per_side + 1);
    ArrayResize(sellLevelsOccupied, pending_orders_per_side + 1);
    ArrayResize(closedOrders, 100); // Array para rastrear órdenes cerradas
    
    // Inicializar arrays de ocupación
    ArrayInitialize(buyLevelsOccupied, false);
    ArrayInitialize(sellLevelsOccupied, false);
    
    // Inicializar distancias
    currentDistanceBuy = distance_between_orders;
    currentDistanceSell = distance_between_orders;
    
    // Verificar operaciones existentes
    CheckExistingPositions();
    
    return(INIT_SUCCEEDED);
}

//+------------------------------------------------------------------+
//| Expert deinitialization function                                  |
//+------------------------------------------------------------------+
void OnDeinit(const int reason)
{
    // Limpieza si es necesario
}

//+------------------------------------------------------------------+
//| Expert tick function                                              |
//+------------------------------------------------------------------+
void OnTick()
{
    // Actualizar información del símbolo
    if(!m_symbol.RefreshRates())
        return;
    
    // Verificar ganancia objetivo
    if(target_profit_usd > 0 && CalculateTotalProfit() >= target_profit_usd)
    {
        CloseAllPositions();
        DeleteAllPendingOrders();
        return;
    }
    
    // Inicialización de operaciones
    if(!isInitialized)
    {
        InitializeTrading();
        isInitialized = true;
    }
    
    // Actualizar contadores
    UpdateCounters();
    
    // Gestionar Break Even
    if(use_break_even)
        ManageBreakEven();
    
    // Gestionar órdenes pendientes
    ManagePendingOrders();
    
    // Autoajustar distancia si está activado
    if(use_auto_adjust_distance)
        AutoAdjustDistance();
        
    // Mostrar información
    ShowInfo();
}

//+------------------------------------------------------------------+
//| Inicializar trading                                              |
//+------------------------------------------------------------------+
void InitializeTrading()
{
    double ask = m_symbol.Ask();
    double bid = m_symbol.Bid();
    
    // Abrir orden inicial Buy SIN STOP LOSS
    if(trade_direction == "both" || trade_direction == "buy_only")
    {
        if(trade.Buy(start_lot, _Symbol, ask, 0, 0, comment_order + "_INITIAL"))
        {
            if(trade.ResultRetcode() == TRADE_RETCODE_DONE)
            {
                // Esperar un poco para obtener el ticket correcto
                Sleep(100);
                
                // Buscar la posición recién abierta
                for(int i = PositionsTotal() - 1; i >= 0; i--)
                {
                    if(m_position.SelectByIndex(i))
                    {
                        if(m_position.Symbol() == _Symbol && 
                           m_position.Magic() == magic_number &&
                           m_position.PositionType() == POSITION_TYPE_BUY &&
                           StringFind(m_position.Comment(), "_INITIAL") >= 0)
                        {
                            initialBuyTicket = m_position.Ticket();
                            lastBuyPrice = m_position.PriceOpen();
                            Print("Orden Buy INICIAL abierta. Ticket: ", initialBuyTicket, " - Esta orden NUNCA se cerrará excepto por TP global");
                            break;
                        }
                    }
                }
            }
        }
    }
    
    // Abrir orden inicial Sell SIN STOP LOSS
    if(trade_direction == "both" || trade_direction == "sell_only")
    {
        if(trade.Sell(start_lot, _Symbol, bid, 0, 0, comment_order + "_INITIAL"))
        {
            if(trade.ResultRetcode() == TRADE_RETCODE_DONE)
            {
                // Esperar un poco para obtener el ticket correcto
                Sleep(100);
                
                // Buscar la posición recién abierta
                for(int i = PositionsTotal() - 1; i >= 0; i--)
                {
                    if(m_position.SelectByIndex(i))
                    {
                        if(m_position.Symbol() == _Symbol && 
                           m_position.Magic() == magic_number &&
                           m_position.PositionType() == POSITION_TYPE_SELL &&
                           StringFind(m_position.Comment(), "_INITIAL") >= 0)
                        {
                            initialSellTicket = m_position.Ticket();
                            lastSellPrice = m_position.PriceOpen();
                            Print("Orden Sell INICIAL abierta. Ticket: ", initialSellTicket, " - Esta orden NUNCA se cerrará excepto por TP global");
                            break;
                        }
                    }
                }
            }
        }
    }
    
    // Colocar órdenes pendientes iniciales
    PlacePendingOrders();
}

//+------------------------------------------------------------------+
//| Colocar órdenes pendientes                                       |
//+------------------------------------------------------------------+
void PlacePendingOrders()
{
    double point = m_symbol.Point();
    
    // Obtener el precio base para los cálculos
    double baseBuyPrice = GetBaseBuyPrice();
    double baseSellPrice = GetBaseSellPrice();
    
    // Contar órdenes pendientes actuales
    int currentBuyStops = 0;
    int currentSellStops = 0;
    
    // Primero contar las órdenes existentes
    for(int i = OrdersTotal() - 1; i >= 0; i--)
    {
        if(m_order.SelectByIndex(i))
        {
            if(m_order.Symbol() != _Symbol || m_order.Magic() != magic_number)
                continue;
            
            if(m_order.OrderType() == ORDER_TYPE_BUY_STOP)
                currentBuyStops++;
            else if(m_order.OrderType() == ORDER_TYPE_SELL_STOP)
                currentSellStops++;
        }
    }
    
    Print("Órdenes pendientes actuales - Buy Stops: ", currentBuyStops, "/", pending_orders_per_side, 
          " | Sell Stops: ", currentSellStops, "/", pending_orders_per_side);
    
    // Buy Stops
    if(trade_direction == "both" || trade_direction == "buy_only")
    {
        int ordersToPlace = pending_orders_per_side - currentBuyStops;
        if(ordersToPlace > 0)
        {
            Print("Necesito colocar ", ordersToPlace, " Buy Stops adicionales");
            
            for(int level = 1; level <= pending_orders_per_side && currentBuyStops < pending_orders_per_side; level++)
            {
                double price = NormalizeDouble(baseBuyPrice + (level * currentDistanceBuy * point), m_symbol.Digits());
                
                // Solo colocar si no existe orden en este precio Y si el precio está por encima del Ask actual
                if(!IsBuyStopAtPrice(price) && price > m_symbol.Ask() + (10 * point))
                {
                    double lot = CalculateLotSize(level);
                    
                    if(lot <= max_lot)
                    {
                        if(trade.BuyStop(lot, price, _Symbol, 0, 0, ORDER_TIME_GTC, 0, comment_order))
                        {
                            currentBuyStops++;
                            Print("✓ Buy Stop colocado exitosamente en nivel ", level, " precio: ", price);
                        }
                        else
                        {
                            Print("✗ Error al colocar Buy Stop en nivel ", level, " precio: ", price, " Error: ", GetLastError());
                        }
                    }
                }
            }
        }
    }
    
    // Sell Stops
    if(trade_direction == "both" || trade_direction == "sell_only")
    {
        int ordersToPlace = pending_orders_per_side - currentSellStops;
        if(ordersToPlace > 0)
        {
            Print("Necesito colocar ", ordersToPlace, " Sell Stops adicionales");
            
            for(int level = 1; level <= pending_orders_per_side && currentSellStops < pending_orders_per_side; level++)
            {
                double price = NormalizeDouble(baseSellPrice - (level * currentDistanceSell * point), m_symbol.Digits());
                
                // Solo colocar si no existe orden en este precio Y si el precio está por debajo del Bid actual
                if(!IsSellStopAtPrice(price) && price < m_symbol.Bid() - (10 * point))
                {
                    double lot = CalculateLotSize(level);
                    
                    if(lot <= max_lot)
                    {
                        if(trade.SellStop(lot, price, _Symbol, 0, 0, ORDER_TIME_GTC, 0, comment_order))
                        {
                            currentSellStops++;
                            Print("✓ Sell Stop colocado exitosamente en nivel ", level, " precio: ", price);
                        }
                        else
                        {
                            Print("✗ Error al colocar Sell Stop en nivel ", level, " precio: ", price, " Error: ", GetLastError());
                        }
                    }
                }
            }
        }
    }
    
    // Verificación final
    Print("Colocación de órdenes completada. Total Buy Stops: ", currentBuyStops, " | Total Sell Stops: ", currentSellStops);
}

//+------------------------------------------------------------------+
//| Calcular tamaño de lote                                         |
//+------------------------------------------------------------------+
double CalculateLotSize(int level)
{
    double lot = start_lot;
    
    for(int i = 1; i <= level; i++)
    {
        lot *= lot_multiplier;
    }
    
    // Normalizar lote
    double minLot = m_symbol.LotsMin();
    double maxLot = m_symbol.LotsMax();
    double stepLot = m_symbol.LotsStep();
    
    lot = MathMax(minLot, lot);
    lot = MathMin(maxLot, lot);
    lot = MathMin(max_lot, lot);
    
    return NormalizeDouble(lot, 2);
}

//+------------------------------------------------------------------+
//| Obtener siguiente nivel de lotaje                               |
//+------------------------------------------------------------------+
double GetNextLotSize(ENUM_ORDER_TYPE orderType)
{
    int maxLevel = 0;
    
    // Contar el nivel más alto actual
    for(int i = PositionsTotal() - 1; i >= 0; i--)
    {
        if(m_position.SelectByIndex(i))
        {
            if(m_position.Symbol() != _Symbol || m_position.Magic() != magic_number)
                continue;
            
            if((orderType == ORDER_TYPE_BUY || orderType == ORDER_TYPE_BUY_STOP) && 
               m_position.PositionType() == POSITION_TYPE_BUY)
            {
                maxLevel++;
            }
            else if((orderType == ORDER_TYPE_SELL || orderType == ORDER_TYPE_SELL_STOP) && 
                    m_position.PositionType() == POSITION_TYPE_SELL)
            {
                maxLevel++;
            }
        }
    }
    
    // Contar también las órdenes pendientes
    for(int i = OrdersTotal() - 1; i >= 0; i--)
    {
        if(m_order.SelectByIndex(i))
        {
            if(m_order.Symbol() != _Symbol || m_order.Magic() != magic_number)
                continue;
            
            if((orderType == ORDER_TYPE_BUY || orderType == ORDER_TYPE_BUY_STOP) && 
               m_order.OrderType() == ORDER_TYPE_BUY_STOP)
            {
                maxLevel++;
            }
            else if((orderType == ORDER_TYPE_SELL || orderType == ORDER_TYPE_SELL_STOP) && 
                    m_order.OrderType() == ORDER_TYPE_SELL_STOP)
            {
                maxLevel++;
            }
        }
    }
    
    return CalculateLotSize(maxLevel + 1);
}

//+------------------------------------------------------------------+
//| Colocar siguiente Buy Stop                                       |
//+------------------------------------------------------------------+
void PlaceNextBuyStop(double lastActivatedPrice)
{
    // Contar Buy Stops actuales
    int currentBuyStops = 0;
    for(int i = OrdersTotal() - 1; i >= 0; i--)
    {
        if(m_order.SelectByIndex(i))
        {
            if(m_order.Symbol() == _Symbol && 
               m_order.Magic() == magic_number &&
               m_order.OrderType() == ORDER_TYPE_BUY_STOP)
            {
                currentBuyStops++;
            }
        }
    }
    
    // Solo colocar si tenemos menos del límite
    if(currentBuyStops < pending_orders_per_side)
    {
        double point = m_symbol.Point();
        double nextPrice = NormalizeDouble(lastActivatedPrice + (currentDistanceBuy * point), m_symbol.Digits());
        
        // Asegurar que esté por encima del Ask actual
        if(nextPrice <= m_symbol.Ask())
        {
            nextPrice = m_symbol.Ask() + (currentDistanceBuy * point);
        }
        
        // Calcular el siguiente lotaje en la secuencia
        double nextLot = GetNextLotSize(ORDER_TYPE_BUY_STOP);
        
        if(nextLot <= max_lot)
        {
            if(trade.BuyStop(nextLot, nextPrice, _Symbol, 0, 0, ORDER_TIME_GTC, 0, comment_order))
            {
                Print("✓ SIGUIENTE Buy Stop colocado en precio: ", nextPrice, " Lot: ", nextLot, 
                      " (progresión desde ", lastActivatedPrice, ")");
            }
        }
    }
}

//+------------------------------------------------------------------+
//| Colocar siguiente Sell Stop                                      |
//+------------------------------------------------------------------+
void PlaceNextSellStop(double lastActivatedPrice)
{
    // Contar Sell Stops actuales
    int currentSellStops = 0;
    for(int i = OrdersTotal() - 1; i >= 0; i--)
    {
        if(m_order.SelectByIndex(i))
        {
            if(m_order.Symbol() == _Symbol && 
               m_order.Magic() == magic_number &&
               m_order.OrderType() == ORDER_TYPE_SELL_STOP)
            {
                currentSellStops++;
            }
        }
    }
    
    // Solo colocar si tenemos menos del límite
    if(currentSellStops < pending_orders_per_side)
    {
        double point = m_symbol.Point();
        double nextPrice = NormalizeDouble(lastActivatedPrice - (currentDistanceSell * point), m_symbol.Digits());
        
        // Asegurar que esté por debajo del Bid actual
        if(nextPrice >= m_symbol.Bid())
        {
            nextPrice = m_symbol.Bid() - (currentDistanceSell * point);
        }
        
        // Calcular el siguiente lotaje en la secuencia
        double nextLot = GetNextLotSize(ORDER_TYPE_SELL_STOP);
        
        if(nextLot <= max_lot)
        {
            if(trade.SellStop(nextLot, nextPrice, _Symbol, 0, 0, ORDER_TIME_GTC, 0, comment_order))
            {
                Print("✓ SIGUIENTE Sell Stop colocado en precio: ", nextPrice, " Lot: ", nextLot,
                      " (progresión desde ", lastActivatedPrice, ")");
            }
        }
    }
}

//+------------------------------------------------------------------+
//| Gestionar Break Even                                             |
//+------------------------------------------------------------------+
void ManageBreakEven()
{
    for(int i = PositionsTotal() - 1; i >= 0; i--)
    {
        if(m_position.SelectByIndex(i))
        {
            if(m_position.Symbol() != _Symbol || m_position.Magic() != magic_number)
                continue;
            
            // IMPORTANTE: Saltar las órdenes iniciales - NO aplicar BE
            if(IsInitialPosition(m_position.Ticket()))
            {
                continue; // No aplicar BE a las posiciones iniciales
            }
            
            double openPrice = m_position.PriceOpen();
            double currentSL = m_position.StopLoss();
            double point = m_symbol.Point();
            double spread = m_symbol.Spread() * point;
            
            // Para posiciones Buy
            if(m_position.PositionType() == POSITION_TYPE_BUY)
            {
                double bePrice = openPrice + (spread_buffer_for_BE * point) + spread;
                
                if(m_symbol.Bid() > bePrice && (currentSL == 0 || currentSL < openPrice))
                {
                    trade.PositionModify(m_position.Ticket(), bePrice, m_position.TakeProfit());
                    Print("BE aplicado a Buy. Ticket: ", m_position.Ticket());
                }
            }
            // Para posiciones Sell
            else if(m_position.PositionType() == POSITION_TYPE_SELL)
            {
                double bePrice = openPrice - (spread_buffer_for_BE * point) - spread;
                
                if(m_symbol.Ask() < bePrice && (currentSL == 0 || currentSL > openPrice))
                {
                    trade.PositionModify(m_position.Ticket(), bePrice, m_position.TakeProfit());
                    Print("BE aplicado a Sell. Ticket: ", m_position.Ticket());
                }
            }
        }
    }
}

//+------------------------------------------------------------------+
//| Gestionar órdenes pendientes                                     |
//+------------------------------------------------------------------+
void ManagePendingOrders()
{
    // Verificar si alguna orden pendiente se activó
    CheckActivatedOrders();
    
    // Mantener siempre las órdenes pendientes necesarias
    static datetime lastCheckTime = 0;
    datetime currentTime = TimeCurrent();
    
    // Verificar cada segundo
    if(currentTime - lastCheckTime >= 1)
    {
        MaintainPendingOrders();
        lastCheckTime = currentTime;
    }
}

//+------------------------------------------------------------------+
//| Mantener órdenes pendientes necesarias                          |
//+------------------------------------------------------------------+
void MaintainPendingOrders()
{
    // Contar órdenes pendientes actuales
    int currentBuyStops = 0;
    int currentSellStops = 0;
    
    for(int i = OrdersTotal() - 1; i >= 0; i--)
    {
        if(m_order.SelectByIndex(i))
        {
            if(m_order.Symbol() != _Symbol || m_order.Magic() != magic_number)
                continue;
            
            if(m_order.OrderType() == ORDER_TYPE_BUY_STOP)
                currentBuyStops++;
            else if(m_order.OrderType() == ORDER_TYPE_SELL_STOP)
                currentSellStops++;
        }
    }
    
    // Para Buy Stops
    if((trade_direction == "both" || trade_direction == "buy_only") && 
       currentBuyStops < pending_orders_per_side)
    {
        // Encontrar el precio más alto de Buy actual
        double highestBuyPrice = GetHighestBuyPrice();
        
        if(highestBuyPrice > 0)
        {
            PlaceNextBuyStop(highestBuyPrice);
        }
        else
        {
            // Si no hay posiciones Buy, usar Ask
            PlaceNextBuyStop(m_symbol.Ask());
        }
    }
    
    // Para Sell Stops
    if((trade_direction == "both" || trade_direction == "sell_only") && 
       currentSellStops < pending_orders_per_side)
    {
        // Encontrar el precio más bajo de Sell actual
        double lowestSellPrice = GetLowestSellPrice();
        
        if(lowestSellPrice < DBL_MAX)
        {
            PlaceNextSellStop(lowestSellPrice);
        }
        else
        {
            // Si no hay posiciones Sell, usar Bid
            PlaceNextSellStop(m_symbol.Bid());
        }
    }
}

//+------------------------------------------------------------------+
//| Obtener precio Buy más alto                                     |
//+------------------------------------------------------------------+
double GetHighestBuyPrice()
{
    double highestPrice = 0;
    
    // Revisar posiciones
    for(int i = PositionsTotal() - 1; i >= 0; i--)
    {
        if(m_position.SelectByIndex(i))
        {
            if(m_position.Symbol() != _Symbol || m_position.Magic() != magic_number)
                continue;
            
            if(m_position.PositionType() == POSITION_TYPE_BUY)
            {
                if(m_position.PriceOpen() > highestPrice)
                    highestPrice = m_position.PriceOpen();
            }
        }
    }
    
    // Revisar órdenes pendientes
    for(int i = OrdersTotal() - 1; i >= 0; i--)
    {
        if(m_order.SelectByIndex(i))
        {
            if(m_order.Symbol() != _Symbol || m_order.Magic() != magic_number)
                continue;
            
            if(m_order.OrderType() == ORDER_TYPE_BUY_STOP)
            {
                if(m_order.PriceOpen() > highestPrice)
                    highestPrice = m_order.PriceOpen();
            }
        }
    }
    
    return highestPrice;
}

//+------------------------------------------------------------------+
//| Obtener precio Sell más bajo                                    |
//+------------------------------------------------------------------+
double GetLowestSellPrice()
{
    double lowestPrice = DBL_MAX;
    
    // Revisar posiciones
    for(int i = PositionsTotal() - 1; i >= 0; i--)
    {
        if(m_position.SelectByIndex(i))
        {
            if(m_position.Symbol() != _Symbol || m_position.Magic() != magic_number)
                continue;
            
            if(m_position.PositionType() == POSITION_TYPE_SELL)
            {
                if(m_position.PriceOpen() < lowestPrice)
                    lowestPrice = m_position.PriceOpen();
            }
        }
    }
    
    // Revisar órdenes pendientes
    for(int i = OrdersTotal() - 1; i >= 0; i--)
    {
        if(m_order.SelectByIndex(i))
        {
            if(m_order.Symbol() != _Symbol || m_order.Magic() != magic_number)
                continue;
            
            if(m_order.OrderType() == ORDER_TYPE_SELL_STOP)
            {
                if(m_order.PriceOpen() < lowestPrice)
                    lowestPrice = m_order.PriceOpen();
            }
        }
    }
    
    return lowestPrice;
}

//+------------------------------------------------------------------+
//| Verificar órdenes activadas                                      |
//+------------------------------------------------------------------+
void CheckActivatedOrders()
{
    // Buscar nuevas posiciones que fueron órdenes pendientes
    for(int i = PositionsTotal() - 1; i >= 0; i--)
    {
        if(m_position.SelectByIndex(i))
        {
            if(m_position.Symbol() != _Symbol || m_position.Magic() != magic_number)
                continue;
            
            // Verificar si es una nueva posición desde la última verificación
            if(m_position.Time() > lastActionTime)
            {
                lastActionTime = m_position.Time();
                
                // NO procesar órdenes iniciales
                if(IsInitialPosition(m_position.Ticket()))
                    continue;
                
                // Aplicar BE a la posición anterior del mismo tipo
                if(m_position.PositionType() == POSITION_TYPE_BUY)
                {
                    ApplyBEToPreviousBuy();
                    buyLevelCounter++;
                    
                    // Eliminar y recolocar Sell Stops cuando se activa un Buy
                    Print("Buy activado en precio: ", m_position.PriceOpen(), ". Reorganizando órdenes pendientes...");
                    
                    // Eliminar Sell Stops antiguos
                    DeleteSellStops();
                    
                    // IMPORTANTE: Colocar inmediatamente la siguiente Buy Stop
                    PlaceNextBuyStop(m_position.PriceOpen());
                }
                else if(m_position.PositionType() == POSITION_TYPE_SELL)
                {
                    ApplyBEToPreviousSell();
                    sellLevelCounter++;
                    
                    // Eliminar y recolocar Buy Stops cuando se activa un Sell
                    Print("Sell activado en precio: ", m_position.PriceOpen(), ". Reorganizando órdenes pendientes...");
                    
                    // Eliminar Buy Stops antiguos
                    DeleteBuyStops();
                    
                    // IMPORTANTE: Colocar inmediatamente la siguiente Sell Stop
                    PlaceNextSellStop(m_position.PriceOpen());
                }
            }
        }
    }
}

//+------------------------------------------------------------------+
//| Aplicar BE a Buy anterior                                        |
//+------------------------------------------------------------------+
void ApplyBEToPreviousBuy()
{
    double lowestPrice = DBL_MAX;
    ulong ticketToModify = 0;
    
    for(int i = PositionsTotal() - 1; i >= 0; i--)
    {
        if(m_position.SelectByIndex(i))
        {
            if(m_position.Symbol() != _Symbol || m_position.Magic() != magic_number)
                continue;
            
            // NO aplicar BE a la posición inicial
            if(IsInitialPosition(m_position.Ticket()))
                continue;
            
            if(m_position.PositionType() == POSITION_TYPE_BUY && 
               m_position.StopLoss() == 0 && 
               m_position.PriceOpen() < lowestPrice)
            {
                lowestPrice = m_position.PriceOpen();
                ticketToModify = m_position.Ticket();
            }
        }
    }
    
    if(ticketToModify > 0 && m_position.SelectByTicket(ticketToModify))
    {
        double bePrice = m_position.PriceOpen() + (spread_buffer_for_BE * m_symbol.Point());
        if(trade.PositionModify(ticketToModify, bePrice, m_position.TakeProfit()))
        {
            Print("BE aplicado a Buy anterior. Ticket: ", ticketToModify);
        }
    }
}

//+------------------------------------------------------------------+
//| Aplicar BE a Sell anterior                                       |
//+------------------------------------------------------------------+
void ApplyBEToPreviousSell()
{
    double highestPrice = 0;
    ulong ticketToModify = 0;
    
    for(int i = PositionsTotal() - 1; i >= 0; i--)
    {
        if(m_position.SelectByIndex(i))
        {
            if(m_position.Symbol() != _Symbol || m_position.Magic() != magic_number)
                continue;
            
            // NO aplicar BE a la posición inicial
            if(IsInitialPosition(m_position.Ticket()))
                continue;
            
            if(m_position.PositionType() == POSITION_TYPE_SELL && 
               m_position.StopLoss() == 0 && 
               m_position.PriceOpen() > highestPrice)
            {
                highestPrice = m_position.PriceOpen();
                ticketToModify = m_position.Ticket();
            }
        }
    }
    
    if(ticketToModify > 0 && m_position.SelectByTicket(ticketToModify))
    {
        double bePrice = m_position.PriceOpen() - (spread_buffer_for_BE * m_symbol.Point());
        if(trade.PositionModify(ticketToModify, bePrice, m_position.TakeProfit()))
        {
            Print("BE aplicado a Sell anterior. Ticket: ", ticketToModify);
        }
    }
}

//+------------------------------------------------------------------+
//| Autoajustar distancia                                            |
//+------------------------------------------------------------------+
void AutoAdjustDistance()
{
    double baseDistance = distance_between_orders;
    
    if(auto_adjust_mode == "orders")
    {
        // Ajustar basado en cantidad de órdenes
        currentDistanceBuy = baseDistance * (1 + (buyOrdersCount - 2) * 0.2);
        currentDistanceSell = baseDistance * (1 + (sellOrdersCount - 2) * 0.2);
    }
    else if(auto_adjust_mode == "float")
    {
        // Ajustar basado en flotante
        double floatingPL = CalculateTotalProfit();
        if(floatingPL < -50) // Si pérdida flotante > 50 USD
        {
            currentDistanceBuy = baseDistance * 1.5;
            currentDistanceSell = baseDistance * 1.5;
        }
    }
    else if(auto_adjust_mode == "speed")
    {
        // Ajustar basado en velocidad del precio (simplificado)
        static double lastPrice = 0;
        static datetime lastTime = 0;
        
        double currentPrice = m_symbol.Bid();
        datetime currentTime = TimeCurrent();
        
        if(lastTime != 0)
        {
            double priceChange = MathAbs(currentPrice - lastPrice);
            double timeElapsed = (double)(currentTime - lastTime);
            
            if(timeElapsed > 0)
            {
                double speed = priceChange / timeElapsed;
                
                if(speed > 0.0001) // Alta velocidad
                {
                    currentDistanceBuy = baseDistance * 0.8;
                    currentDistanceSell = baseDistance * 0.8;
                }
                else // Baja velocidad
                {
                    currentDistanceBuy = baseDistance * 1.2;
                    currentDistanceSell = baseDistance * 1.2;
                }
            }
        }
        
        lastPrice = currentPrice;
        lastTime = currentTime;
    }
}

//+------------------------------------------------------------------+
//| Actualizar contadores                                            |
//+------------------------------------------------------------------+
void UpdateCounters()
{
    buyOrdersCount = 0;
    sellOrdersCount = 0;
    
    // Contar posiciones
    for(int i = PositionsTotal() - 1; i >= 0; i--)
    {
        if(m_position.SelectByIndex(i))
        {
            if(m_position.Symbol() != _Symbol || m_position.Magic() != magic_number)
                continue;
            
            if(m_position.PositionType() == POSITION_TYPE_BUY)
                buyOrdersCount++;
            else if(m_position.PositionType() == POSITION_TYPE_SELL)
                sellOrdersCount++;
        }
    }
    
    // Contar órdenes pendientes
    for(int i = OrdersTotal() - 1; i >= 0; i--)
    {
        if(m_order.SelectByIndex(i))
        {
            if(m_order.Symbol() != _Symbol || m_order.Magic() != magic_number)
                continue;
            
            if(m_order.OrderType() == ORDER_TYPE_BUY_STOP)
                buyOrdersCount++;
            else if(m_order.OrderType() == ORDER_TYPE_SELL_STOP)
                sellOrdersCount++;
        }
    }
}

//+------------------------------------------------------------------+
//| Calcular ganancia total                                          |
//+------------------------------------------------------------------+
double CalculateTotalProfit()
{
    double totalProfit = 0;
    
    for(int i = PositionsTotal() - 1; i >= 0; i--)
    {
        if(m_position.SelectByIndex(i))
        {
            if(m_position.Symbol() != _Symbol || m_position.Magic() != magic_number)
                continue;
            
            totalProfit += m_position.Profit() + m_position.Swap() + m_position.Commission();
        }
    }
    
    return totalProfit;
}

//+------------------------------------------------------------------+
//| Verificar si necesita recolocar órdenes                         |
//+------------------------------------------------------------------+
bool NeedToReplacePendingOrders()
{
    int buyStopsCount = 0;
    int sellStopsCount = 0;
    
    // Contar órdenes pendientes actuales
    for(int i = OrdersTotal() - 1; i >= 0; i--)
    {
        if(m_order.SelectByIndex(i))
        {
            if(m_order.Symbol() != _Symbol || m_order.Magic() != magic_number)
                continue;
            
            if(m_order.OrderType() == ORDER_TYPE_BUY_STOP)
                buyStopsCount++;
            else if(m_order.OrderType() == ORDER_TYPE_SELL_STOP)
                sellStopsCount++;
        }
    }
    
    // Imprimir información de depuración
    static int lastBuyCount = -1;
    static int lastSellCount = -1;
    
    if(buyStopsCount != lastBuyCount || sellStopsCount != lastSellCount)
    {
        Print("Buy Stops actuales: ", buyStopsCount, " / ", pending_orders_per_side, 
              " | Sell Stops actuales: ", sellStopsCount, " / ", pending_orders_per_side);
        lastBuyCount = buyStopsCount;
        lastSellCount = sellStopsCount;
    }
    
    // Solo retornar true si realmente faltan órdenes
    bool needBuyStops = (trade_direction == "both" || trade_direction == "buy_only") && 
                        buyStopsCount < pending_orders_per_side;
    bool needSellStops = (trade_direction == "both" || trade_direction == "sell_only") && 
                         sellStopsCount < pending_orders_per_side;
    
    return (needBuyStops || needSellStops);
}

//+------------------------------------------------------------------+
//| Verificar si hay Buy Stop en nivel                              |
//+------------------------------------------------------------------+
bool IsBuyStopAtLevel(int level)
{
    double targetPrice = m_symbol.Ask() + (level * currentDistanceBuy * m_symbol.Point());
    
    for(int i = OrdersTotal() - 1; i >= 0; i--)
    {
        if(m_order.SelectByIndex(i))
        {
            if(m_order.Symbol() != _Symbol || m_order.Magic() != magic_number)
                continue;
            
            if(m_order.OrderType() == ORDER_TYPE_BUY_STOP)
            {
                if(MathAbs(m_order.PriceOpen() - targetPrice) < m_symbol.Point() * 10)
                    return true;
            }
        }
    }
    
    return false;
}

//+------------------------------------------------------------------+
//| Verificar si hay Sell Stop en nivel                             |
//+------------------------------------------------------------------+
bool IsSellStopAtLevel(int level)
{
    double targetPrice = m_symbol.Bid() - (level * currentDistanceSell * m_symbol.Point());
    
    for(int i = OrdersTotal() - 1; i >= 0; i--)
    {
        if(m_order.SelectByIndex(i))
        {
            if(m_order.Symbol() != _Symbol || m_order.Magic() != magic_number)
                continue;
            
            if(m_order.OrderType() == ORDER_TYPE_SELL_STOP)
            {
                if(MathAbs(m_order.PriceOpen() - targetPrice) < m_symbol.Point() * 10)
                    return true;
            }
        }
    }
    
    return false;
}

//+------------------------------------------------------------------+
//| Cerrar todas las posiciones                                      |
//+------------------------------------------------------------------+
void CloseAllPositions()
{
    for(int i = PositionsTotal() - 1; i >= 0; i--)
    {
        if(m_position.SelectByIndex(i))
        {
            if(m_position.Symbol() != _Symbol || m_position.Magic() != magic_number)
                continue;
            
            trade.PositionClose(m_position.Ticket());
        }
    }
}

//+------------------------------------------------------------------+
//| Eliminar todas las órdenes pendientes                           |
//+------------------------------------------------------------------+
void DeleteAllPendingOrders()
{
    for(int i = OrdersTotal() - 1; i >= 0; i--)
    {
        if(m_order.SelectByIndex(i))
        {
            if(m_order.Symbol() != _Symbol || m_order.Magic() != magic_number)
                continue;
            
            trade.OrderDelete(m_order.Ticket());
        }
    }
}

//+------------------------------------------------------------------+
//| Verificar posiciones existentes                                  |
//+------------------------------------------------------------------+
void CheckExistingPositions()
{
    bool hasBuy = false;
    bool hasSell = false;
    
    for(int i = PositionsTotal() - 1; i >= 0; i--)
    {
        if(m_position.SelectByIndex(i))
        {
            if(m_position.Symbol() != _Symbol || m_position.Magic() != magic_number)
                continue;
            
            if(m_position.PositionType() == POSITION_TYPE_BUY)
                hasBuy = true;
            else if(m_position.PositionType() == POSITION_TYPE_SELL)
                hasSell = true;
        }
    }
    
    // Si ya hay operaciones, marcar como inicializado
    if(hasBuy || hasSell)
    {
        isInitialized = true;
        // Guardar los tickets de las posiciones iniciales
        SaveInitialPositionTickets();
    }
}

//+------------------------------------------------------------------+
//| Gestión de eventos de trade                                      |
//+------------------------------------------------------------------+
void OnTrade()
{
    // Verificar cambios en las posiciones
    static int lastPositionsTotal = 0;
    static int lastOrdersTotal = 0;
    
    int currentPositionsTotal = PositionsTotal();
    int currentOrdersTotal = OrdersTotal();
    
    // Imprimir información de depuración
    if(currentPositionsTotal != lastPositionsTotal || currentOrdersTotal != lastOrdersTotal)
    {
        Print("=== OnTrade Event ===");
        Print("Posiciones: ", lastPositionsTotal, " -> ", currentPositionsTotal);
        Print("Órdenes: ", lastOrdersTotal, " -> ", currentOrdersTotal);
    }
    
    // Si se redujo el número de posiciones, verificar cierres
    if(currentPositionsTotal < lastPositionsTotal)
    {
        Print("Detectada reducción de posiciones. Verificando cierres en BE...");
        CheckAllRecentClosures();
    }
    
    // Si aumentaron las posiciones, verificar activaciones
    if(currentPositionsTotal > lastPositionsTotal)
    {
        Print("Detectado aumento de posiciones. Verificando activaciones...");
        CheckActivatedOrders();
    }
    
    lastPositionsTotal = currentPositionsTotal;
    lastOrdersTotal = currentOrdersTotal;
}

//+------------------------------------------------------------------+
//| Verificar todos los cierres recientes                           |
//+------------------------------------------------------------------+
void CheckAllRecentClosures()
{
    // Variables para rastrear deals procesados
    static ulong processedDeals[];
    static int processedCount = 0;
    
    // Seleccionar historial completo
    if(!HistorySelect(0, TimeCurrent()))
    {
        Print("Error al seleccionar historial");
        return;
    }
    
    int totalDeals = HistoryDealsTotal();
    Print("Total deals en historial: ", totalDeals);
    
    // Revisar los últimos deals
    for(int i = totalDeals - 1; i >= MathMax(0, totalDeals - 10); i--)
    {
        ulong dealTicket = HistoryDealGetTicket(i);
        if(dealTicket == 0)
            continue;
        
        // Verificar si ya procesamos este deal
        bool alreadyProcessed = false;
        for(int j = 0; j < processedCount; j++)
        {
            if(processedDeals[j] == dealTicket)
            {
                alreadyProcessed = true;
                break;
            }
        }
        
        if(alreadyProcessed)
            continue;
        
        // Verificar si es de nuestro EA
        if(HistoryDealGetInteger(dealTicket, DEAL_MAGIC) != magic_number)
            continue;
        if(HistoryDealGetString(dealTicket, DEAL_SYMBOL) != _Symbol)
            continue;
        
        // Solo deals de salida
        ENUM_DEAL_ENTRY dealEntry = (ENUM_DEAL_ENTRY)HistoryDealGetInteger(dealTicket, DEAL_ENTRY);
        if(dealEntry != DEAL_ENTRY_OUT)
            continue;
        
        Print("Analizando deal de salida #", dealTicket);
        
        // Obtener información del deal
        ulong positionId = HistoryDealGetInteger(dealTicket, DEAL_POSITION_ID);
        double closePrice = HistoryDealGetDouble(dealTicket, DEAL_PRICE);
        double volume = HistoryDealGetDouble(dealTicket, DEAL_VOLUME);
        ENUM_DEAL_TYPE dealType = (ENUM_DEAL_TYPE)HistoryDealGetInteger(dealTicket, DEAL_TYPE);
        
        // Analizar si fue cierre en BE
        if(AnalyzeBreakEvenClosure(positionId, dealTicket))
        {
            Print("¡CONFIRMADO CIERRE EN BREAK EVEN!");
            
            // Colocar orden al mercado inversa
            if(dealType == DEAL_TYPE_SELL) // Era un Buy que se cerró
            {
                Print("Era un BUY cerrado en BE. Colocando SELL al mercado...");
                PlaceMarketSell(volume, "BE_REVERSE");
            }
            else if(dealType == DEAL_TYPE_BUY) // Era un Sell que se cerró
            {
                Print("Era un SELL cerrado en BE. Colocando BUY al mercado...");
                PlaceMarketBuy(volume, "BE_REVERSE");
            }
        }
        
        // Agregar a procesados
        ArrayResize(processedDeals, processedCount + 1);
        processedDeals[processedCount] = dealTicket;
        processedCount++;
    }
}

//+------------------------------------------------------------------+
//| Analizar si fue cierre en break-even                            |
//+------------------------------------------------------------------+
bool AnalyzeBreakEvenClosure(ulong positionId, ulong closeDealTicket)
{
    // Seleccionar todos los deals de esta posición
    if(!HistorySelectByPosition(positionId))
    {
        Print("No se pudo seleccionar historial de posición ", positionId);
        return false;
    }
    
    int deals = HistoryDealsTotal();
    Print("Deals de la posición: ", deals);
    
    double openPrice = 0;
    double closePrice = 0;
    double totalProfit = 0;
    double totalCommission = 0;
    double totalSwap = 0;
    bool isInitialOrder = false;
    ENUM_DEAL_TYPE openType = DEAL_TYPE_BUY;
    
    // Analizar todos los deals de la posición
    for(int i = 0; i < deals; i++)
    {
        ulong ticket = HistoryDealGetTicket(i);
        
        ENUM_DEAL_ENTRY entry = (ENUM_DEAL_ENTRY)HistoryDealGetInteger(ticket, DEAL_ENTRY);
        
        if(entry == DEAL_ENTRY_IN)
        {
            openPrice = HistoryDealGetDouble(ticket, DEAL_PRICE);
            openType = (ENUM_DEAL_TYPE)HistoryDealGetInteger(ticket, DEAL_TYPE);
            string comment = HistoryDealGetString(ticket, DEAL_COMMENT);
            
            if(StringFind(comment, "_INITIAL") >= 0)
            {
                isInitialOrder = true;
                Print("Es una orden inicial - NO procesar");
                return false;
            }
            
            Print("Precio apertura: ", openPrice, " Tipo: ", EnumToString(openType));
        }
        else if(entry == DEAL_ENTRY_OUT)
        {
            closePrice = HistoryDealGetDouble(ticket, DEAL_PRICE);
            Print("Precio cierre: ", closePrice);
        }
        
        // Acumular profit, commission y swap
        totalProfit += HistoryDealGetDouble(ticket, DEAL_PROFIT);
        totalCommission += HistoryDealGetDouble(ticket, DEAL_COMMISSION);
        totalSwap += HistoryDealGetDouble(ticket, DEAL_SWAP);
    }
    
    double netResult = totalProfit + totalCommission + totalSwap;
    Print("Resultado neto: ", netResult, " (Profit: ", totalProfit, 
          " Commission: ", totalCommission, " Swap: ", totalSwap, ")");
    
    // Calcular la diferencia de precio esperada para BE
    double point = m_symbol.Point();
    double expectedBE = 0;
    
    if(openType == DEAL_TYPE_BUY)
    {
        expectedBE = openPrice + (spread_buffer_for_BE * point);
        Print("BE esperado para BUY: ", expectedBE);
    }
    else
    {
        expectedBE = openPrice - (spread_buffer_for_BE * point);
        Print("BE esperado para SELL: ", expectedBE);
    }
    
    // Verificar si se cerró cerca del BE
    double priceDiff = MathAbs(closePrice - expectedBE);
    bool isPriceNearBE = priceDiff < (20 * point); // Tolerancia de 20 puntos
    bool isProfitNearZero = MathAbs(netResult) < 5.0; // Tolerancia de $5
    
    Print("Diferencia de precio al BE: ", priceDiff / point, " puntos");
    Print("¿Precio cerca de BE?: ", isPriceNearBE);
    Print("¿Profit cerca de cero?: ", isProfitNearZero);
    
    return isPriceNearBE || isProfitNearZero;
}

//+------------------------------------------------------------------+
//| Colocar Buy al mercado                                           |
//+------------------------------------------------------------------+
void PlaceMarketBuy(double lot, string addComment)
{
    double ask = m_symbol.Ask();
    string fullComment = comment_order + "_" + addComment;
    
    Print("Intentando BUY al mercado: ", lot, " lotes @ ", ask);
    
    if(trade.Buy(lot, _Symbol, ask, 0, 0, fullComment))
    {
        Print("✓ BUY AL MERCADO ejecutada exitosamente");
        Print("  - Precio: ", ask);
        Print("  - Lotaje: ", lot);
        Print("  - Order: ", trade.ResultOrder());
        Print("  - Deal: ", trade.ResultDeal());
    }
    else
    {
        Print("✗ Error al colocar Buy al mercado: ", trade.ResultRetcode(), 
              " - ", trade.ResultRetcodeDescription());
    }
}

//+------------------------------------------------------------------+
//| Colocar Sell al mercado                                          |
//+------------------------------------------------------------------+
void PlaceMarketSell(double lot, string addComment)
{
    double bid = m_symbol.Bid();
    string fullComment = comment_order + "_" + addComment;
    
    Print("Intentando SELL al mercado: ", lot, " lotes @ ", bid);
    
    if(trade.Sell(lot, _Symbol, bid, 0, 0, fullComment))
    {
        Print("✓ SELL AL MERCADO ejecutada exitosamente");
        Print("  - Precio: ", bid);
        Print("  - Lotaje: ", lot);
        Print("  - Order: ", trade.ResultOrder());
        Print("  - Deal: ", trade.ResultDeal());
    }
    else
    {
        Print("✗ Error al colocar Sell al mercado: ", trade.ResultRetcode(), 
              " - ", trade.ResultRetcodeDescription());
    }
}

//+------------------------------------------------------------------+
//| Verificar si necesita revertir dirección                        |
//+------------------------------------------------------------------+
void CheckForReversal()
{
    int buyCount = 0;
    int sellCount = 0;
    
    for(int i = PositionsTotal() - 1; i >= 0; i--)
    {
        if(m_position.SelectByIndex(i))
        {
            if(m_position.Symbol() != _Symbol || m_position.Magic() != magic_number)
                continue;
            
            if(m_position.PositionType() == POSITION_TYPE_BUY)
                buyCount++;
            else if(m_position.PositionType() == POSITION_TYPE_SELL)
                sellCount++;
        }
    }
    
    // Si solo queda una posición de un lado, eliminar pendientes del otro lado
    if(buyCount == 1 && sellCount == 0)
    {
        // Eliminar todos los Buy Stops y colocar Sell Stops
        DeleteBuyStops();
        buyLevelCounter = 0;
    }
    else if(sellCount == 1 && buyCount == 0)
    {
        // Eliminar todos los Sell Stops y colocar Buy Stops
        DeleteSellStops();
        sellLevelCounter = 0;
    }
}

//+------------------------------------------------------------------+
//| Eliminar Buy Stops                                               |
//+------------------------------------------------------------------+
void DeleteBuyStops()
{
    for(int i = OrdersTotal() - 1; i >= 0; i--)
    {
        if(m_order.SelectByIndex(i))
        {
            if(m_order.Symbol() != _Symbol || m_order.Magic() != magic_number)
                continue;
            
            if(m_order.OrderType() == ORDER_TYPE_BUY_STOP)
                trade.OrderDelete(m_order.Ticket());
        }
    }
}

//+------------------------------------------------------------------+
//| Eliminar Sell Stops                                              |
//+------------------------------------------------------------------+
void DeleteSellStops()
{
    for(int i = OrdersTotal() - 1; i >= 0; i--)
    {
        if(m_order.SelectByIndex(i))
        {
            if(m_order.Symbol() != _Symbol || m_order.Magic() != magic_number)
                continue;
            
            if(m_order.OrderType() == ORDER_TYPE_SELL_STOP)
                trade.OrderDelete(m_order.Ticket());
        }
    }
}

//+------------------------------------------------------------------+
//| Función de depuración - Mostrar información en chart            |
//+------------------------------------------------------------------+
void ShowInfo()
{
    string info = "";
    info += "=== EA Acorralamiento Anti-Martingala ===\n";
    info += "Buy Orders: " + IntegerToString(buyOrdersCount) + "\n";
    info += "Sell Orders: " + IntegerToString(sellOrdersCount) + "\n";
    info += "Floating P/L: " + DoubleToString(CalculateTotalProfit(), 2) + " USD\n";
    info += "Buy Distance: " + DoubleToString(currentDistanceBuy, 0) + " points\n";
    info += "Sell Distance: " + DoubleToString(currentDistanceSell, 0) + " points\n";
    
    Comment(info);
}

//+------------------------------------------------------------------+
//| Verificar si era una posición inicial                           |
//+------------------------------------------------------------------+
bool WasInitialPosition(ulong positionId)
{
    // Verificar en el historial si tenía el comentario _INITIAL
    if(HistorySelectByPosition(positionId))
    {
        int deals = HistoryDealsTotal();
        for(int i = 0; i < deals; i++)
        {
            ulong dealTicket = HistoryDealGetTicket(i);
            string comment = HistoryDealGetString(dealTicket, DEAL_COMMENT);
            if(StringFind(comment, "_INITIAL") >= 0)
                return true;
        }
    }
    return false;
}

//+------------------------------------------------------------------+
//| Gestionar activación de órdenes pendientes                      |
//+------------------------------------------------------------------+
void OnPendingOrderActivated(ENUM_ORDER_TYPE activatedType, double activatedPrice)
{
    // Cuando se activa una orden pendiente, eliminar las del lado contrario
    if(activatedType == ORDER_TYPE_BUY || activatedType == ORDER_TYPE_BUY_STOP)
    {
        Print("Buy Stop activado en ", activatedPrice, ". Eliminando Sell Stops y recolocándolos...");
        
        // Eliminar todos los Sell Stops
        DeleteSellStops();
        
        // Esperar un poco y recolocar con nueva distancia
        Sleep(100);
        PlacePendingOrders();
    }
    else if(activatedType == ORDER_TYPE_SELL || activatedType == ORDER_TYPE_SELL_STOP)
    {
        Print("Sell Stop activado en ", activatedPrice, ". Eliminando Buy Stops y recolocándolos...");
        
        // Eliminar todos los Buy Stops
        DeleteBuyStops();
        
        // Esperar un poco y recolocar con nueva distancia
        Sleep(100);
        PlacePendingOrders();
    }
}

//+------------------------------------------------------------------+
//| Verificar si es una posición inicial                            |
//+------------------------------------------------------------------+
bool IsInitialPosition(ulong positionTicket)
{
    // Verificar por ticket directo primero
    if(positionTicket == initialBuyTicket || positionTicket == initialSellTicket)
        return true;
    
    // Verificar por comentario como respaldo
    if(!m_position.SelectByTicket(positionTicket))
        return false;
    
    // Verificar si tiene "_INITIAL" en el comentario
    if(StringFind(m_position.Comment(), "_INITIAL") >= 0)
        return true;
    
    return false;
}

//+------------------------------------------------------------------+
//| Guardar tickets de posiciones iniciales al reconectar           |
//+------------------------------------------------------------------+
void SaveInitialPositionTickets()
{
    datetime oldestBuyTime = D'2099.12.31';
    datetime oldestSellTime = D'2099.12.31';
    
    for(int i = PositionsTotal() - 1; i >= 0; i--)
    {
        if(m_position.SelectByIndex(i))
        {
            if(m_position.Symbol() != _Symbol || m_position.Magic() != magic_number)
                continue;
            
            // Primero verificar por comentario
            if(StringFind(m_position.Comment(), "_INITIAL") >= 0)
            {
                if(m_position.PositionType() == POSITION_TYPE_BUY)
                {
                    initialBuyTicket = m_position.Ticket();
                    Print("Posición Buy INICIAL encontrada al reconectar. Ticket: ", initialBuyTicket);
                }
                else if(m_position.PositionType() == POSITION_TYPE_SELL)
                {
                    initialSellTicket = m_position.Ticket();
                    Print("Posición Sell INICIAL encontrada al reconectar. Ticket: ", initialSellTicket);
                }
            }
            // Si no tiene comentario _INITIAL, buscar por tiempo más antiguo
            else
            {
                if(m_position.PositionType() == POSITION_TYPE_BUY && m_position.Time() < oldestBuyTime)
                {
                    oldestBuyTime = m_position.Time();
                    if(initialBuyTicket == 0) // Solo si no se encontró por comentario
                        initialBuyTicket = m_position.Ticket();
                }
                
                if(m_position.PositionType() == POSITION_TYPE_SELL && m_position.Time() < oldestSellTime)
                {
                    oldestSellTime = m_position.Time();
                    if(initialSellTicket == 0) // Solo si no se encontró por comentario
                        initialSellTicket = m_position.Ticket();
                }
            }
        }
    }
}

//+------------------------------------------------------------------+
//| Verificar si hay Buy Stop en precio específico                  |
//+------------------------------------------------------------------+
bool IsBuyStopAtPrice(double price)
{
    double tolerance = currentDistanceBuy * m_symbol.Point() * 0.5; // 50% de la distancia como tolerancia
    
    for(int i = OrdersTotal() - 1; i >= 0; i--)
    {
        if(m_order.SelectByIndex(i))
        {
            if(m_order.Symbol() != _Symbol || m_order.Magic() != magic_number)
                continue;
            
            if(m_order.OrderType() == ORDER_TYPE_BUY_STOP)
            {
                // Verificar si hay una orden cerca de este precio
                if(MathAbs(m_order.PriceOpen() - price) < tolerance)
                    return true;
            }
        }
    }
    
    return false;
}

//+------------------------------------------------------------------+
//| Verificar si hay Sell Stop en precio específico                 |
//+------------------------------------------------------------------+
bool IsSellStopAtPrice(double price)
{
    double tolerance = currentDistanceSell * m_symbol.Point() * 0.5; // 50% de la distancia como tolerancia
    
    for(int i = OrdersTotal() - 1; i >= 0; i--)
    {
        if(m_order.SelectByIndex(i))
        {
            if(m_order.Symbol() != _Symbol || m_order.Magic() != magic_number)
                continue;
            
            if(m_order.OrderType() == ORDER_TYPE_SELL_STOP)
            {
                // Verificar si hay una orden cerca de este precio
                if(MathAbs(m_order.PriceOpen() - price) < tolerance)
                    return true;
            }
        }
    }
    
    return false;
}

//+------------------------------------------------------------------+
//| Obtener precio base para Buy Stops                              |
//+------------------------------------------------------------------+
double GetBaseBuyPrice()
{
    // Buscar la posición Buy más alta (más reciente)
    double highestBuyPrice = 0;
    
    for(int i = PositionsTotal() - 1; i >= 0; i--)
    {
        if(m_position.SelectByIndex(i))
        {
            if(m_position.Symbol() != _Symbol || m_position.Magic() != magic_number)
                continue;
            
            if(m_position.PositionType() == POSITION_TYPE_BUY)
            {
                if(m_position.PriceOpen() > highestBuyPrice)
                    highestBuyPrice = m_position.PriceOpen();
            }
        }
    }
    
    // Si no hay posiciones Buy, usar el Ask actual
    return (highestBuyPrice > 0) ? highestBuyPrice : m_symbol.Ask();
}

//+------------------------------------------------------------------+
//| Obtener precio base para Sell Stops                             |
//+------------------------------------------------------------------+
double GetBaseSellPrice()
{
    // Buscar la posición Sell más baja (más reciente)
    double lowestSellPrice = DBL_MAX;
    
    for(int i = PositionsTotal() - 1; i >= 0; i--)
    {
        if(m_position.SelectByIndex(i))
        {
            if(m_position.Symbol() != _Symbol || m_position.Magic() != magic_number)
                continue;
            
            if(m_position.PositionType() == POSITION_TYPE_SELL)
            {
                if(m_position.PriceOpen() < lowestSellPrice)
                    lowestSellPrice = m_position.PriceOpen();
            }
        }
    }
    
    // Si no hay posiciones Sell, usar el Bid actual
    return (lowestSellPrice < DBL_MAX) ? lowestSellPrice : m_symbol.Bid();
}
