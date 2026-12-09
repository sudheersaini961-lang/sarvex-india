import React, { useState } from 'react';
import {
  X,
  Plus,
  Minus,
  Trash2,
  ShoppingBag,
  ShieldCheck,
  Truck,
  ArrowRight
} from 'lucide-react';
import { useMarketplace } from '../lib/marketplaceStore';

interface CartDrawerProps {
  isOpen: boolean;
  onClose: () => void;
  onProceedToCheckout: () => void;
}

export const CartDrawer: React.FC<CartDrawerProps> = ({
  isOpen,
  onClose,
  onProceedToCheckout,
}) => {
  const {
    cart,
    updateCartQuantity,
    removeFromCart,
    clearCart,
    cartTotalAmount,
    cartTotalMrp,
    cartTotalSavings,
    marketplaceWritesEnabled,
    isSupabaseConnected,
  } = useMarketplace();
  const [cartError, setCartError] = useState<string | null>(null);

  if (!isOpen) return null;

  const writesBlocked = !marketplaceWritesEnabled;
  const hasArchivedItem = cart.some((item) => Boolean(item.product.isArchived));

  const runCartAction = async (fn: () => Promise<void>) => {
    setCartError(null);
    try {
      await fn();
    } catch (err: any) {
      setCartError(err?.message || 'Unable to update cart.');
    }
  };

  return (
    <div className="fixed inset-0 z-50 bg-black/60 backdrop-blur-xs flex justify-end">
      <div className="bg-white w-full max-w-md h-full flex flex-col shadow-2xl animate-in slide-in-from-right duration-200">
        {/* Header */}
        <div className="px-4 py-3 bg-[#1e3a8a] text-white flex items-center justify-between">
          <div className="flex items-center gap-2">
            <ShoppingBag size={20} className="text-orange-400" />
            <h3 className="font-bold text-base">Shopping Cart</h3>
            <span className="text-xs bg-blue-800 text-blue-200 px-2 py-0.5 rounded-full font-medium">
              {cart.reduce((s, i) => s + i.quantity, 0)} items
            </span>
          </div>
          <button
            onClick={onClose}
            className="p-1 text-blue-200 hover:text-white rounded-full hover:bg-blue-800"
            aria-label="Close"
          >
            <X size={20} />
          </button>
        </div>

        {/* Delivery info banner */}
        <div className="bg-emerald-50 px-4 py-2 border-b border-emerald-100 flex items-center justify-between text-xs text-emerald-800 font-medium">
          <span className="flex items-center gap-1.5">
            <Truck size={14} className="text-emerald-600" />
            <span><strong>Cash on Delivery</strong> supported on checkout</span>
          </span>
          <span className="text-emerald-700 font-bold">Pay at Doorstep</span>
        </div>

        {/* Cart items list or empty state */}
        <div className="flex-1 overflow-y-auto p-4 space-y-3">
          {writesBlocked && (
            <div className="p-2.5 bg-amber-50 border border-amber-200 rounded-xl text-xs font-medium text-amber-900">
              Marketplace writes are paused. Cart edits and COD checkout are temporarily disabled.
            </div>
          )}

          {hasArchivedItem && (
            <div className="p-2.5 bg-red-50 border border-red-200 rounded-xl text-xs font-medium text-red-700">
              One or more items in your cart were archived by the seller or admin. Remove archived items before checkout.
            </div>
          )}

          {cartError && (
            <div className="p-2.5 bg-red-50 border border-red-200 rounded-xl text-xs font-medium text-red-700">
              {cartError}
            </div>
          )}

          {cart.length === 0 ? (
            <div className="text-center py-12 px-4">
              <div className="w-16 h-16 bg-blue-50 text-[#1e3a8a] rounded-full flex items-center justify-center mx-auto mb-3">
                <ShoppingBag size={32} />
              </div>
              <h4 className="font-bold text-gray-800 text-base mb-1">Your Cart is Empty</h4>
              <p className="text-xs text-gray-500 mb-4 max-w-xs mx-auto">
                Add products from verified marketplace sellers to place a Cash on Delivery order.
              </p>
              <button
                onClick={onClose}
                className="px-5 py-2.5 bg-[#1e3a8a] text-white font-bold text-xs rounded-xl shadow hover:bg-blue-800 transition"
              >
                Start Shopping Now
              </button>
            </div>
          ) : (
            <>
              <div className="flex justify-between items-center pb-1">
                <span className="text-xs font-bold text-gray-500 uppercase tracking-wider">
                  Items in your bag
                </span>
                <button
                  onClick={() => void runCartAction(clearCart)}
                  disabled={writesBlocked}
                  className="text-xs text-red-600 hover:underline flex items-center gap-1 disabled:opacity-40"
                >
                  <Trash2 size={12} /> Clear all
                </button>
              </div>

              {cart.map(({ product, quantity }) => (
                <div
                  key={product.id}
                  className="flex gap-3 p-3 bg-white border border-gray-200 rounded-xl shadow-xs"
                >
                  <img
                    src={product.imageUrl}
                    alt={product.title}
                    className="w-18 h-18 rounded-lg object-cover bg-gray-50 shrink-0"
                  />
                  <div className="flex-1 min-w-0 flex flex-col justify-between">
                    <div>
                      <h4 className="text-xs font-bold text-gray-900 truncate">
                        {product.title}
                      </h4>
                      <p className="text-[10px] text-gray-500 truncate">
                        Seller: {product.sellerName}
                      </p>
                      <div className="flex items-baseline gap-1.5 mt-1">
                        <span className="text-xs font-extrabold text-[#1e3a8a]">
                          ₹{(product.price * quantity).toLocaleString('en-IN')}
                        </span>
                        {product.mrp > product.price && (
                          <span className="text-[10px] text-gray-400 line-through">
                            ₹{(product.mrp * quantity).toLocaleString('en-IN')}
                          </span>
                        )}
                      </div>
                    </div>

                    {/* Quantity Selector */}
                    <div className="flex items-center justify-between mt-2 pt-2 border-t border-gray-100">
                      <div className="flex items-center border border-gray-300 rounded-lg overflow-hidden bg-gray-50">
                        <button
                          onClick={() => void runCartAction(() => updateCartQuantity(product.id, quantity - 1))}
                          disabled={writesBlocked}
                          className="px-2 py-1 text-gray-600 hover:bg-gray-200 transition disabled:opacity-40"
                          aria-label="Decrease quantity"
                        >
                          <Minus size={12} />
                        </button>
                        <span className="px-3 text-xs font-bold text-gray-800">
                          {quantity}
                        </span>
                        <button
                          onClick={() => void runCartAction(() => updateCartQuantity(product.id, quantity + 1))}
                          disabled={writesBlocked || quantity >= product.stock || Boolean(product.isArchived)}
                          className="px-2 py-1 text-gray-600 hover:bg-gray-200 transition disabled:opacity-40"
                          aria-label="Increase quantity"
                        >
                          <Plus size={12} />
                        </button>
                      </div>

                      <button
                        onClick={() => void runCartAction(() => removeFromCart(product.id))}
                        disabled={writesBlocked}
                        className="text-gray-400 hover:text-red-600 p-1 transition disabled:opacity-40"
                        title="Remove"
                      >
                        <Trash2 size={14} />
                      </button>
                    </div>
                  </div>
                </div>
              ))}

              {/* Price Details Breakdown */}
              <div className="bg-gray-50 rounded-xl p-3.5 border border-gray-200/80 space-y-2 mt-4 text-xs">
                <h4 className="font-bold text-gray-900 uppercase text-[11px] tracking-wider border-b border-gray-200 pb-1.5">
                  Price Details (INR)
                </h4>
                <div className="flex justify-between text-gray-600">
                  <span>Price ({cart.length} items)</span>
                  <span>₹{cartTotalMrp.toLocaleString('en-IN')}</span>
                </div>
                {cartTotalSavings > 0 && (
                  <div className="flex justify-between text-emerald-700 font-medium">
                    <span>Discount on MRP</span>
                    <span>-₹{cartTotalSavings.toLocaleString('en-IN')}</span>
                  </div>
                )}
                <div className="flex justify-between text-gray-600">
                  <span>Shipping</span>
                  <span className="text-gray-700 font-semibold">Included / As listed</span>
                </div>
                <div className="flex justify-between font-extrabold text-gray-900 pt-2 border-t border-gray-200 text-sm">
                  <span>Total Payable (COD)</span>
                  <span className="text-[#1e3a8a]">₹{cartTotalAmount.toLocaleString('en-IN')}</span>
                </div>
                {cartTotalSavings > 0 && (
                  <p className="text-[11px] text-emerald-800 font-semibold bg-emerald-100/70 p-2 rounded-lg text-center">
                    You save ₹{cartTotalSavings.toLocaleString('en-IN')} on MRP.
                  </p>
                )}
              </div>

              {/* COD note */}
              <div className="flex items-center gap-2 p-2.5 bg-blue-50/70 rounded-xl border border-blue-100 text-xs text-[#1e3a8a]">
                <ShieldCheck size={18} className="shrink-0 text-[#f97316]" />
                <span className="text-[11px]">
                  Pay cash at delivery. No online prepayment required.
                </span>
              </div>
            </>
          )}
        </div>

        {/* Footer Checkout Button */}
        {cart.length > 0 && (
          <div className="p-3 bg-white border-t border-gray-200">
            <div className="flex items-center justify-between mb-2 px-1">
              <div>
                <span className="text-[10px] text-gray-500 uppercase font-bold">Total Payable</span>
                <p className="text-lg font-black text-[#1e3a8a]">
                  ₹{cartTotalAmount.toLocaleString('en-IN')}
                </p>
              </div>
              <span className="text-[11px] text-emerald-700 font-bold bg-emerald-50 px-2 py-0.5 rounded">
                Cash On Delivery
              </span>
            </div>

            <button
              onClick={() => {
                onClose();
                onProceedToCheckout();
              }}
              disabled={writesBlocked || hasArchivedItem}
              className="w-full py-3 bg-[#f97316] hover:bg-orange-600 text-white font-extrabold text-sm rounded-xl shadow-lg transition tap-effect flex items-center justify-center gap-2 disabled:opacity-50 disabled:cursor-not-allowed"
            >
              <span>
                {writesBlocked
                  ? 'Checkout Paused (Writes Disabled)'
                  : hasArchivedItem
                  ? 'Remove Archived Items First'
                  : 'Proceed to Cash on Delivery Checkout'}
              </span>
              <ArrowRight size={16} />
            </button>
          </div>
        )}
      </div>
    </div>
  );
};
