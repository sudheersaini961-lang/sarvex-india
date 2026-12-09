import React, { useState } from 'react';
import {
  X,
  Package,
  CheckCircle2,
  MapPin,
  Phone,
  XCircle,
  AlertCircle,
  Lock,
} from 'lucide-react';
import { Order, OrderStatus } from '../types/marketplace';
import { useMarketplace } from '../lib/marketplaceStore';

interface OrderTrackingModalProps {
  order: Order | null;
  onClose: () => void;
}

const ORDER_STEPS: { status: OrderStatus; label: string; desc: string }[] = [
  {
    status: 'placed',
    label: 'Order Placed (COD)',
    desc: 'The order record was created in the marketplace database.',
  },
  {
    status: 'confirmed',
    label: 'Verified by Seller',
    desc: 'The seller confirmed the order for fulfillment.',
  },
  {
    status: 'packed',
    label: 'Packed for Dispatch',
    desc: 'The seller packed the items and prepared handover.',
  },
  {
    status: 'shipped',
    label: 'Marked as Shipped',
    desc: 'Package handed over for transit.',
  },
  {
    status: 'out_for_delivery',
    label: 'Out for Delivery',
    desc: 'Marked out for doorstep delivery.',
  },
  {
    status: 'delivered',
    label: 'Delivered',
    desc: 'Marked as delivered in the marketplace database.',
  },
];

export const OrderTrackingModal: React.FC<OrderTrackingModalProps> = ({
  order,
  onClose,
}) => {
  const {
    updateOrderItemsStatus,
    cancelOrder,
    cancelOrderItem,
    activeRole,
    currentSeller,
    currentUser,
    orders,
    sellerOrders,
    marketplaceWritesEnabled,
  } = useMarketplace();
  const [confirmCancel, setConfirmCancel] = useState(false);
  const [actionError, setActionError] = useState('');
  const [isBusy, setIsBusy] = useState(false);

  if (!order) return null;

  const liveOrder =
    (activeRole === 'seller'
      ? sellerOrders.find((o) => o.id === order.id || o.databaseId === order.databaseId)
      : undefined) ||
    orders.find((o) => o.id === order.id || o.databaseId === order.databaseId) ||
    sellerOrders.find((o) => o.id === order.id || o.databaseId === order.databaseId) ||
    order;
  const currentStepIndex = ORDER_STEPS.findIndex((s) => s.status === liveOrder.status);
  const isCancelled = liveOrder.status === 'cancelled';
  const isQuarantined =
    liveOrder.financialReconciliationStatus === 'quarantined_legacy_mismatch';

  const originalTotal = Number(liveOrder.totalAmount || 0);
  const cancelledTotal = Number(liveOrder.cancelledAmount ?? (isCancelled ? originalTotal : 0));
  const codPayable = Number(
    liveOrder.activeTotalAmount ?? (isCancelled ? 0 : Math.max(0, originalTotal - cancelledTotal))
  );

  const hasDeliveredItem = liveOrder.items.some((i) => i.itemStatus === 'delivered');
  const hasBlockedCustomerItem = liveOrder.items.some((i) =>
    ['packed', 'shipped', 'out_for_delivery', 'delivered'].includes(i.itemStatus || 'placed')
  );
  const hasCancellableCustomerItem = liveOrder.items.some((i) =>
    ['placed', 'confirmed'].includes(i.itemStatus || 'placed')
  );

  const canCustomerCancelWhole =
    activeRole === 'customer' &&
    Boolean(currentUser && liveOrder.customerId === currentUser.id) &&
    !isQuarantined &&
    !isCancelled &&
    !hasBlockedCustomerItem &&
    hasCancellableCustomerItem &&
    Boolean(liveOrder.databaseId);

  const isApprovedSeller = Boolean(currentSeller && currentSeller.status === 'approved');
  const isSellerOwnerForItem = (sellerId: string) =>
    Boolean(isApprovedSeller && currentSeller && sellerId === currentSeller.id);

  // Strict V4.1 seller transition chain per item: placed -> confirmed -> packed -> shipped
  const sellerNextTransition: Partial<Record<OrderStatus, OrderStatus>> = {
    placed: 'confirmed',
    confirmed: 'packed',
    packed: 'shipped',
  };

  const adminTransitions: Record<OrderStatus, OrderStatus[]> = {
    placed: ['confirmed', 'packed', 'shipped', 'out_for_delivery', 'delivered'],
    confirmed: ['packed', 'shipped', 'out_for_delivery', 'delivered'],
    packed: ['shipped', 'out_for_delivery', 'delivered'],
    shipped: ['out_for_delivery', 'delivered'],
    out_for_delivery: ['delivered'],
    delivered: [],
    cancelled: [],
  };

  const handleCancelOrder = async () => {
    setActionError('');
    setIsBusy(true);
    try {
      await cancelOrder(liveOrder.id);
      setConfirmCancel(false);
    } catch (err: any) {
      setActionError(err?.message || 'Unable to cancel this order.');
    } finally {
      setIsBusy(false);
    }
  };

  const handleCancelItem = async (itemId: string) => {
    setActionError('');
    setIsBusy(true);
    try {
      await cancelOrderItem(itemId);
    } catch (err: any) {
      setActionError(err?.message || 'Unable to cancel this order item.');
    } finally {
      setIsBusy(false);
    }
  };

  const handleItemsStatusUpdate = async (itemIds: string[], nextStatus: OrderStatus) => {
    setActionError('');
    setIsBusy(true);
    try {
      await updateOrderItemsStatus(itemIds, nextStatus);
    } catch (err: any) {
      setActionError(err?.message || 'Unable to update order item status.');
    } finally {
      setIsBusy(false);
    }
  };

  // Compute eligible item batches strictly from individual item states & ownership (never liveOrder.status)
  const scopedQuickActions: { status: OrderStatus; itemIds: string[] }[] =
    isQuarantined || isCancelled
      ? []
      : activeRole === 'admin' && currentUser?.role === 'admin'
      ? (['confirmed', 'packed', 'shipped', 'out_for_delivery', 'delivered'] as OrderStatus[])
          .map((targetStatus) => ({
            status: targetStatus,
            itemIds: liveOrder.items
              .filter((it) => {
                const st = (it.itemStatus || 'placed') as OrderStatus;
                return (adminTransitions[st] || []).includes(targetStatus);
              })
              .map((it) => it.id),
          }))
          .filter((entry) => entry.itemIds.length > 0)
      : activeRole === 'seller' && isApprovedSeller
      ? (['confirmed', 'packed', 'shipped'] as OrderStatus[])
          .map((targetStatus) => ({
            status: targetStatus,
            itemIds: liveOrder.items
              .filter((it) => {
                if (!isSellerOwnerForItem(it.sellerId)) return false;
                const st = (it.itemStatus || 'placed') as OrderStatus;
                return sellerNextTransition[st] === targetStatus;
              })
              .map((it) => it.id),
          }))
          .filter((entry) => entry.itemIds.length > 0)
      : [];

  return (
    <div className="fixed inset-0 z-50 bg-black/60 backdrop-blur-xs flex justify-center items-end sm:items-center p-0 sm:p-4">
      <div className="bg-white w-full max-w-lg max-h-[92vh] rounded-t-2xl sm:rounded-2xl flex flex-col overflow-hidden shadow-2xl animate-in slide-in-from-bottom duration-200">
        {/* Header */}
        <div className="px-4 py-3 bg-[#1e3a8a] text-white flex items-center justify-between">
          <div className="flex items-center gap-2">
            <Package size={20} className="text-orange-400" />
            <div>
              <h3 className="font-bold text-sm sm:text-base">Order #{liveOrder.id}</h3>
              <p className="text-[11px] text-blue-200">
                Placed on{' '}
                {new Date(liveOrder.createdAt).toLocaleDateString('en-IN', {
                  day: 'numeric',
                  month: 'short',
                  year: 'numeric',
                })}
              </p>
            </div>
          </div>
          <button
            onClick={onClose}
            className="p-1 text-blue-200 hover:text-white rounded-full"
            aria-label="Close"
          >
            <X size={20} />
          </button>
        </div>

        {/* Scrollable Body */}
        <div className="flex-1 overflow-y-auto p-4 space-y-4">
          {!marketplaceWritesEnabled && (
            <div className="p-3 bg-amber-50 border border-amber-200 text-amber-900 text-xs rounded-xl font-medium flex items-center gap-2">
              <Lock size={15} className="shrink-0" />
              <span>Marketplace writes are currently paused for verification. Read-only tracking is active.</span>
            </div>
          )}

          {isQuarantined && (
            <div className="p-3 bg-red-50 border border-red-200 text-red-800 text-xs rounded-xl font-semibold flex items-start gap-2">
              <AlertCircle size={15} className="shrink-0 mt-0.5" />
              <span>
                Quarantined Order: Totals mismatched legacy records and require database administrator reconciliation before updates or cancellations can proceed.
              </span>
            </div>
          )}

          {actionError && (
            <div className="p-3 bg-red-50 border border-red-200 text-red-700 text-xs rounded-xl font-medium flex items-center gap-2">
              <AlertCircle size={15} className="shrink-0" />
              <span>{actionError}</span>
            </div>
          )}

          {/* Status & Option A COD Financial Summary */}
          <div
            className={`p-3 rounded-xl flex items-center justify-between border ${
              isCancelled
                ? 'bg-red-50 border-red-200'
                : 'bg-emerald-50 border-emerald-200'
            }`}
          >
            <div>
              <span
                className={`text-[10px] font-bold uppercase tracking-wider ${
                  isCancelled ? 'text-red-700' : 'text-emerald-800'
                }`}
              >
                Current Status
              </span>
              <h4
                className={`text-sm font-extrabold capitalize flex items-center gap-1.5 ${
                  isCancelled ? 'text-red-900' : 'text-emerald-950'
                }`}
              >
                {isCancelled && <XCircle size={15} className="text-red-600" />}
                {liveOrder.status.replace(/_/g, ' ')}
              </h4>
            </div>
            <div className="text-right space-y-0.5">
              <span className="text-[10px] font-bold text-gray-500 uppercase block">
                COD Payable Due
              </span>
              <p className="text-sm font-black text-[#1e3a8a]">
                ₹{codPayable.toLocaleString('en-IN')} (COD)
              </p>
              <p className="text-[10px] text-gray-600">
                Original: ₹{originalTotal.toLocaleString('en-IN')}
                {cancelledTotal > 0 ? ` • Cancelled: -₹${cancelledTotal.toLocaleString('en-IN')}` : ''}
              </p>
            </div>
          </div>

          {/* Delivery Stepper */}
          {!isCancelled ? (
            <div className="bg-gray-50 rounded-xl p-4 border border-gray-200">
              <h4 className="text-xs font-bold text-gray-800 uppercase tracking-wider mb-3">
                Delivery Progress
              </h4>

              <div className="space-y-4 relative">
                {ORDER_STEPS.map((step, idx) => {
                  const isPassed = idx <= currentStepIndex;
                  const isCurrent = idx === currentStepIndex;

                  return (
                    <div key={step.status} className="flex items-start gap-3 relative">
                      {idx < ORDER_STEPS.length - 1 && (
                        <div
                          className={`absolute left-3.5 top-7 bottom-0 w-0.5 -ml-[1px] ${
                            isPassed && idx < currentStepIndex
                              ? 'bg-emerald-600'
                              : 'bg-gray-300'
                          }`}
                          style={{ height: 'calc(100% + 4px)' }}
                        />
                      )}

                      <div
                        className={`w-7 h-7 rounded-full flex items-center justify-center shrink-0 z-10 ${
                          isCurrent
                            ? 'bg-[#1e3a8a] text-white ring-4 ring-blue-100 shadow'
                            : isPassed
                            ? 'bg-emerald-600 text-white'
                            : 'bg-gray-200 text-gray-400'
                        }`}
                      >
                        {isPassed ? (
                          <CheckCircle2 size={16} />
                        ) : (
                          <span className="text-[10px] font-bold">{idx + 1}</span>
                        )}
                      </div>

                      <div className="flex-1 pb-1">
                        <p
                          className={`text-xs font-bold ${
                            isCurrent
                              ? 'text-[#1e3a8a]'
                              : isPassed
                              ? 'text-gray-900'
                              : 'text-gray-400'
                          }`}
                        >
                          {step.label}
                        </p>
                        <p className="text-[11px] text-gray-500 leading-tight mt-0.5">
                          {step.desc}
                        </p>
                      </div>
                    </div>
                  );
                })}
              </div>
            </div>
          ) : (
            <div className="p-3 bg-red-50/70 border border-red-200 rounded-xl text-xs text-red-800">
              This order has been cancelled and product stock has been restored to inventory.
            </div>
          )}

          {/* Customer Whole-Order Cancel (when all items eligible) */}
          {canCustomerCancelWhole && (
            <div className="p-3 bg-gray-50 border border-gray-200 rounded-xl space-y-2">
              {!confirmCancel ? (
                <button
                  type="button"
                  disabled={!marketplaceWritesEnabled || isBusy}
                  onClick={() => setConfirmCancel(true)}
                  className="w-full py-2 text-xs font-bold text-red-700 bg-red-50 hover:bg-red-100 border border-red-200 rounded-lg transition disabled:opacity-50"
                >
                  Cancel Entire Order Before Packing
                </button>
              ) : (
                <div className="space-y-2">
                  <p className="text-xs font-semibold text-gray-800">
                    Confirm cancelling order #{liveOrder.id}? Stock will be returned to sellers.
                  </p>
                  <div className="flex gap-2">
                    <button
                      type="button"
                      disabled={isBusy || !marketplaceWritesEnabled}
                      onClick={() => void handleCancelOrder()}
                      className="flex-1 py-2 text-xs font-bold text-white bg-red-600 hover:bg-red-700 rounded-lg disabled:opacity-50"
                    >
                      {isBusy ? 'Cancelling...' : 'Yes, Cancel Order'}
                    </button>
                    <button
                      type="button"
                      disabled={isBusy}
                      onClick={() => setConfirmCancel(false)}
                      className="flex-1 py-2 text-xs font-bold text-gray-700 bg-white border border-gray-300 rounded-lg"
                    >
                      Keep Order
                    </button>
                  </div>
                </div>
              )}
            </div>
          )}

          {/* Admin / Seller Scoped Item-Level Quick Actions */}
          {(activeRole === 'seller' || activeRole === 'admin') && !isCancelled && !isQuarantined && (
            <div className="p-3 bg-amber-50 border border-amber-200 rounded-xl space-y-2">
              <span className="text-[11px] font-bold text-amber-900 block">
                Manage Order Fulfillment ({activeRole === 'seller' ? 'Your Store Items Only' : 'Admin'}):
              </span>
              {scopedQuickActions.length > 0 || (activeRole === 'admin' && currentUser?.role === 'admin' && !hasDeliveredItem) ? (
                <div className="flex flex-wrap gap-1.5">
                  {scopedQuickActions.map(({ status, itemIds }) => (
                    <button
                      key={status}
                      disabled={isBusy || !marketplaceWritesEnabled}
                      onClick={() => void handleItemsStatusUpdate(itemIds, status)}
                      className="px-2.5 py-1 text-[11px] font-bold rounded-lg border transition bg-white text-gray-700 border-gray-300 hover:bg-gray-100 disabled:opacity-50"
                    >
                      Set eligible ({itemIds.length}) → {status.replace(/_/g, ' ')}
                    </button>
                  ))}
                  {activeRole === 'admin' && currentUser?.role === 'admin' && liveOrder.databaseId && !hasDeliveredItem && (
                    <button
                      disabled={isBusy || !marketplaceWritesEnabled}
                      onClick={() => void handleCancelOrder()}
                      className="px-2.5 py-1 text-[11px] font-bold rounded-lg border bg-red-50 text-red-700 border-red-200 hover:bg-red-100 disabled:opacity-50"
                    >
                      Cancel & Restock Order
                    </button>
                  )}
                </div>
              ) : (
                <p className="text-[11px] text-amber-800">
                  {activeRole === 'seller'
                    ? 'No owned items have pending seller fulfillment steps. View item statuses below.'
                    : 'No remaining forward item transitions available for this order.'}
                </p>
              )}
            </div>
          )}

          {/* Items Summary with Per-Item Fulfillment & Ownership-Checked Cancellation */}
          <div className="bg-white rounded-xl border border-gray-200 p-3 space-y-2">
            <h4 className="text-xs font-bold text-gray-800 uppercase tracking-wider">
              Package Contents ({liveOrder.items.length})
            </h4>
            <div className="divide-y divide-gray-100">
              {liveOrder.items.map((item) => {
                const st = (item.itemStatus || 'placed') as OrderStatus;
                const ownedByCurrentSeller = isSellerOwnerForItem(item.sellerId);
                const sellerNextStep =
                  activeRole === 'seller' && ownedByCurrentSeller && !isQuarantined
                    ? sellerNextTransition[st]
                    : undefined;
                const adminItemSteps =
                  activeRole === 'admin' && currentUser?.role === 'admin' && !isQuarantined
                    ? adminTransitions[st] || []
                    : [];

                const canCancelThisItem =
                  !isQuarantined &&
                  marketplaceWritesEnabled &&
                  (activeRole === 'admin'
                    ? Boolean(currentUser?.role === 'admin') && st !== 'delivered' && st !== 'cancelled'
                    : activeRole === 'seller'
                    ? ownedByCurrentSeller && (st === 'placed' || st === 'confirmed')
                    : Boolean(currentUser && liveOrder.customerId === currentUser.id) &&
                      (st === 'placed' || st === 'confirmed'));

                return (
                  <div key={item.id} className="py-2.5 space-y-1.5 text-xs">
                    <div className="flex items-center justify-between gap-2">
                      <div className="flex items-center gap-2.5 min-w-0">
                        {item.imageUrl ? (
                          <img
                            src={item.imageUrl}
                            alt={item.title}
                            className="w-10 h-10 rounded-md object-cover bg-gray-50 shrink-0"
                          />
                        ) : (
                          <div className="w-10 h-10 rounded-md bg-gray-100 shrink-0" />
                        )}
                        <div className="min-w-0">
                          <p className="font-semibold text-gray-900 truncate max-w-[200px]">
                            {item.title}
                          </p>
                          <div className="flex items-center gap-2 mt-0.5">
                            <span className="text-[10px] text-gray-500">Qty: {item.quantity}</span>
                            <span
                              className={`text-[9px] font-bold px-1.5 py-0.2 rounded-full capitalize ${
                                st === 'cancelled'
                                  ? 'bg-red-100 text-red-700'
                                  : st === 'delivered'
                                  ? 'bg-emerald-100 text-emerald-800'
                                  : 'bg-blue-100 text-[#1e3a8a]'
                              }`}
                            >
                              {st.replace(/_/g, ' ')}
                            </span>
                            {activeRole === 'seller' && !ownedByCurrentSeller && (
                              <span className="text-[9px] font-semibold text-gray-400">
                                Another Seller
                              </span>
                            )}
                          </div>
                        </div>
                      </div>
                      <span
                        className={`font-bold shrink-0 ${
                          st === 'cancelled' ? 'text-gray-400 line-through' : 'text-[#1e3a8a]'
                        }`}
                      >
                        ₹{(item.price * item.quantity).toLocaleString('en-IN')}
                      </span>
                    </div>

                    {(sellerNextStep || adminItemSteps.length > 0 || canCancelThisItem) && (
                      <div className="flex flex-wrap gap-1.5 justify-end">
                        {sellerNextStep && (
                          <button
                            type="button"
                            disabled={isBusy || !marketplaceWritesEnabled}
                            onClick={() => void handleItemsStatusUpdate([item.id], sellerNextStep)}
                            className="px-2.5 py-1 text-[10px] font-bold text-[#1e3a8a] bg-blue-50 hover:bg-blue-100 border border-blue-200 rounded-md disabled:opacity-50 capitalize"
                          >
                            {sellerNextStep === 'confirmed'
                              ? 'Confirm Item'
                              : sellerNextStep === 'packed'
                              ? 'Mark Packed'
                              : 'Hand to Courier (Ship)'}
                          </button>
                        )}
                        {adminItemSteps.map((nextSt) => (
                          <button
                            key={nextSt}
                            type="button"
                            disabled={isBusy || !marketplaceWritesEnabled}
                            onClick={() => void handleItemsStatusUpdate([item.id], nextSt)}
                            className="px-2 py-1 text-[10px] font-bold text-gray-700 bg-gray-100 hover:bg-gray-200 border border-gray-200 rounded-md disabled:opacity-50 capitalize"
                          >
                            → {nextSt.replace(/_/g, ' ')}
                          </button>
                        ))}
                        {canCancelThisItem && (
                          <button
                            type="button"
                            disabled={isBusy || !marketplaceWritesEnabled}
                            onClick={() => void handleCancelItem(item.id)}
                            className="px-2.5 py-1 text-[10px] font-bold text-red-700 bg-red-50 hover:bg-red-100 border border-red-200 rounded-md disabled:opacity-50"
                          >
                            Cancel Item & Restock
                          </button>
                        )}
                      </div>
                    )}
                  </div>
                );
              })}
            </div>
          </div>

          {/* Delivery Address */}
          <div className="bg-white rounded-xl border border-gray-200 p-3 text-xs space-y-1">
            <h4 className="font-bold text-gray-800 uppercase tracking-wider flex items-center gap-1.5">
              <MapPin size={14} className="text-[#f97316]" /> Delivery Destination
            </h4>
            <p className="font-semibold text-gray-900">{liveOrder.customerName}</p>
            <p className="text-gray-600 leading-snug">{liveOrder.shippingAddress}</p>
            <p className="text-gray-600">
              {liveOrder.city}, {liveOrder.state} -{' '}
              <strong className="text-gray-900 font-mono">{liveOrder.pincode}</strong>
            </p>
            <p className="text-gray-600 flex items-center gap-1 pt-1 font-mono">
              <Phone size={12} className="text-gray-400" /> +91 {liveOrder.customerPhone}
            </p>
          </div>
        </div>

        {/* Footer */}
        <div className="p-3 bg-white border-t border-gray-200">
          <button
            onClick={onClose}
            className="w-full py-2.5 bg-gray-100 hover:bg-gray-200 text-gray-800 font-bold text-xs rounded-xl transition tap-effect"
          >
            Close Tracking
          </button>
        </div>
      </div>
    </div>
  );
};
