require 'rails_helper'

RSpec.describe Entity, :type => :model do
  context "Validations" do
    it { expect(subject).to validate_presence_of(:name) }
    it { expect(subject).to validate_presence_of(:domain) }
    it { expect(subject).to validate_presence_of(:config) }
  end

  describe '.current' do
    after { Entity.current = nil }

    it 'mantém uma entidade diferente em cada thread' do
      agua_branca = instance_double(Entity, domain: 'diario.aguabranca.ensino.site')
      caninde = instance_double(Entity, domain: 'diario.caninde.ensino.site')

      Entity.current = agua_branca

      visto_na_thread = nil
      thread = Thread.new do
        Entity.current = caninde
        visto_na_thread = Entity.current
      end
      thread.join

      expect(Entity.current).to eq(agua_branca)
      expect(visto_na_thread).to eq(caninde)
    end
  end

  describe '#using_connection' do
    let(:entity) { Entity.find_by(domain: 'test.host') }

    before do
      allow(entity).to receive(:connection_spec).and_return(database: 'idiario_test')
      allow(ActiveRecord::Base).to receive(:using_connection).and_yield
    end

    after { Entity.current = nil }

    it 'define a entidade atual durante o bloco e restaura a anterior' do
      previous = instance_double(Entity, domain: 'diario.caninde.ensino.site')
      Entity.current = previous

      entity.using_connection do
        expect(Entity.current).to eq(entity)
      end

      expect(Entity.current).to eq(previous)
    end

    it 'restaura a entidade anterior quando o bloco falha' do
      previous = instance_double(Entity, domain: 'diario.caninde.ensino.site')
      Entity.current = previous

      expect {
        entity.using_connection { raise 'falha no tenant' }
      }.to raise_error('falha no tenant')

      expect(Entity.current).to eq(previous)
    end
  end
end
